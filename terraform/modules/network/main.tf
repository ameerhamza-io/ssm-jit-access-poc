variable "name" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }
variable "private_subnet_cidr" { type = string }
variable "interface_endpoints" { type = list(string) }

data "aws_availability_zones" "available" {
  state = "available"
}

# ---------------------------------------------------------------------------
# VPC with a single private subnet (one AZ). No internet gateway, no NAT.
# ---------------------------------------------------------------------------
resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true # required for interface endpoint private DNS
  enable_dns_hostnames = true

  tags = { Name = "${var.name}-vpc" }
}

# Lock down the VPC's default security group (no rules).
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name}-default-sg-unused" }
}

resource "aws_subnet" "private" {
  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.private_subnet_cidr
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = false

  tags = { Name = "${var.name}-private-a" }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name}-private-rt" }
}

resource "aws_route_table_association" "private" {
  subnet_id      = aws_subnet.private.id
  route_table_id = aws_route_table.private.id
}

# ---------------------------------------------------------------------------
# Security groups
# ---------------------------------------------------------------------------
resource "aws_security_group" "endpoints" {
  name        = "${var.name}-vpce"
  description = "Interface VPC endpoints - HTTPS from inside the VPC only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${var.name}-vpce" }
}

resource "aws_vpc_security_group_ingress_rule" "endpoints_https" {
  security_group_id = aws_security_group.endpoints.id
  description       = "HTTPS from the VPC"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.vpc_cidr
}

resource "aws_security_group" "instances" {
  name        = "${var.name}-instances"
  description = "Demo servers - NO inbound rules; outbound HTTPS to VPC endpoints and S3 only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${var.name}-instances" }
}

resource "aws_vpc_security_group_egress_rule" "instances_https_vpc" {
  security_group_id = aws_security_group.instances.id
  description       = "HTTPS to interface endpoints"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = var.vpc_cidr
}

resource "aws_vpc_security_group_egress_rule" "instances_https_s3" {
  security_group_id = aws_security_group.instances.id
  description       = "HTTPS to S3 via the gateway endpoint"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = aws_vpc_endpoint.s3.prefix_list_id
}

# ---------------------------------------------------------------------------
# VPC endpoints
# ---------------------------------------------------------------------------
resource "aws_vpc_endpoint" "interface" {
  for_each = toset(var.interface_endpoints)

  vpc_id              = aws_vpc.this.id
  service_name        = "com.amazonaws.${var.region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = [aws_subnet.private.id]
  security_group_ids  = [aws_security_group.endpoints.id]
  private_dns_enabled = true

  tags = { Name = "${var.name}-${each.key}" }
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${var.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.private.id]

  tags = { Name = "${var.name}-s3" }
}

output "vpc_id" { value = aws_vpc.this.id }
output "private_subnet_id" { value = aws_subnet.private.id }
output "instance_security_group_id" { value = aws_security_group.instances.id }
output "endpoint_ids" {
  value = concat([for e in aws_vpc_endpoint.interface : e.id], [aws_vpc_endpoint.s3.id])
}
