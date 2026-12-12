variable "name" { type = string }
variable "region" { type = string }
variable "subnet_id" { type = string }
variable "security_group_id" { type = string }
variable "kms_key_arn" { type = string }
variable "audit_bucket_arn" { type = string }
variable "linux_instance_type" { type = string }
variable "windows_instance_type" { type = string }
variable "windows_demo_username" { type = string }
variable "windows_demo_user_is_admin" { type = bool }
variable "permissions_boundary_arn" {
  type    = string
  default = null
}
variable "node_tags" {
  type = object({
    linux      = map(string)
    windows    = map(string)
    windows_dc = map(string)
  })
}

# Latest AWS-published AMIs (looked up through public SSM parameters).
data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

data "aws_ssm_parameter" "windows2022" {
  name = "/aws/service/ami-windows-latest/Windows_Server-2022-English-Full-Base"
}

# ---------------------------------------------------------------------------
# Instance roles (one for Linux, one shared by the Windows servers)
# ---------------------------------------------------------------------------
data "aws_iam_policy_document" "ec2_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

# Session logs to S3 + KMS session encryption (common to both roles).
data "aws_iam_policy_document" "session_logging" {
  statement {
    sid       = "WriteSessionLogs"
    actions   = ["s3:PutObject"]
    resources = ["${var.audit_bucket_arn}/*"]
  }
  statement {
    sid       = "ReadBucketEncryption"
    actions   = ["s3:GetEncryptionConfiguration"]
    resources = [var.audit_bucket_arn]
  }
  statement {
    sid       = "UseDemoKey"
    actions   = ["kms:Decrypt", "kms:GenerateDataKey"]
    resources = [var.kms_key_arn]
  }
}

resource "aws_iam_role" "linux" {
  name                 = "${var.name}-linux-instance"
  assume_role_policy   = data.aws_iam_policy_document.ec2_trust.json
  permissions_boundary = var.permissions_boundary_arn
}

resource "aws_iam_role" "windows" {
  name                 = "${var.name}-windows-instance"
  assume_role_policy   = data.aws_iam_policy_document.ec2_trust.json
  permissions_boundary = var.permissions_boundary_arn
}

resource "aws_iam_role_policy_attachment" "core" {
  for_each   = { linux = aws_iam_role.linux.name, windows = aws_iam_role.windows.name }
  role       = each.value
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "session_logging" {
  for_each = { linux = aws_iam_role.linux.name, windows = aws_iam_role.windows.name }
  name     = "session-logging"
  role     = each.value
  policy   = data.aws_iam_policy_document.session_logging.json
}

data "aws_iam_policy_document" "windows_password" {
  statement {
    sid       = "ReadDemoUserPassword"
    actions   = ["ssm:GetParameter"]
    resources = [aws_ssm_parameter.windows_password.arn]
  }
}

resource "aws_iam_role_policy" "windows_password" {
  name   = "read-demo-user-password"
  role   = aws_iam_role.windows.name
  policy = data.aws_iam_policy_document.windows_password.json
}

resource "aws_iam_instance_profile" "linux" {
  name = "${var.name}-linux-instance"
  role = aws_iam_role.linux.name
}

resource "aws_iam_instance_profile" "windows" {
  name = "${var.name}-windows-instance"
  role = aws_iam_role.windows.name
}

# ---------------------------------------------------------------------------
# Windows demo user password (generated, stored encrypted in Parameter Store)
# ---------------------------------------------------------------------------
resource "random_password" "windows" {
  length           = 20
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
  override_special = "!#%*-_=+"
}

resource "aws_ssm_parameter" "windows_password" {
  name        = "/${var.name}/windows/${var.windows_demo_username}/password"
  description = "Password of the local Windows demo user used for Fleet Manager Remote Desktop"
  type        = "SecureString"
  key_id      = var.kms_key_arn
  value       = random_password.windows.result
}

locals {
  windows_user_data = templatefile("${path.module}/windows-user-data.ps1.tftpl", {
    region         = var.region
    username       = var.windows_demo_username
    parameter_name = aws_ssm_parameter.windows_password.name
    make_admin     = var.windows_demo_user_is_admin
  })

  windows_servers = {
    windows    = { name = "${var.name}-windows-app", tags = var.node_tags.windows }
    windows_dc = { name = "${var.name}-windows-dc", tags = var.node_tags.windows_dc }
  }
}

# ---------------------------------------------------------------------------
# Instances (private subnet, no public IP, no key pair, IMDSv2 only)
# ---------------------------------------------------------------------------
resource "aws_instance" "linux" {
  ami                         = data.aws_ssm_parameter.al2023.insecure_value
  instance_type               = var.linux_instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [var.security_group_id]
  iam_instance_profile        = aws_iam_instance_profile.linux.name
  associate_public_ip_address = false

  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
  }

  tags = merge(var.node_tags.linux, { Name = "${var.name}-linux" })

  lifecycle {
    ignore_changes = [ami]
  }
}

resource "aws_instance" "windows" {
  for_each = local.windows_servers

  ami                         = data.aws_ssm_parameter.windows2022.insecure_value
  instance_type               = var.windows_instance_type
  subnet_id                   = var.subnet_id
  vpc_security_group_ids      = [var.security_group_id]
  iam_instance_profile        = aws_iam_instance_profile.windows.name
  associate_public_ip_address = false
  user_data                   = local.windows_user_data
  user_data_replace_on_change = true

  metadata_options {
    http_tokens   = "required"
    http_endpoint = "enabled"
  }

  root_block_device {
    encrypted   = true
    volume_type = "gp3"
    volume_size = 50
  }

  tags = merge(each.value.tags, { Name = each.value.name })

  lifecycle {
    ignore_changes = [ami]
  }

  depends_on = [aws_iam_role_policy.windows_password, aws_iam_role_policy_attachment.core]
}

output "instances" {
  value = merge(
    {
      linux = {
        id   = aws_instance.linux.id
        name = aws_instance.linux.tags["Name"]
        tags = var.node_tags.linux
      }
    },
    {
      for k, v in aws_instance.windows : k => {
        id   = v.id
        name = v.tags["Name"]
        tags = local.windows_servers[k].tags
      }
    }
  )
}

output "windows_password_parameter" {
  value = aws_ssm_parameter.windows_password.name
}
