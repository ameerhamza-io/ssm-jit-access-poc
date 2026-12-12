# ---------------------------------------------------------------------------
# Account / naming
# ---------------------------------------------------------------------------
variable "account_id" {
  description = "AWS account ID to deploy into. The provider refuses to run against any other account."
  type        = string
}

variable "region" {
  description = "AWS Region. Must support the Systems Manager unified console, just-in-time node access and RDP recording (preflight.sh checks this)."
  type        = string
}

variable "project_name" {
  description = "Short, lowercase prefix used in resource names."
  type        = string
  default     = "jit-demo"
}

variable "extra_tags" {
  description = "Additional tags applied to every resource."
  type        = map(string)
  default     = {}
}

# ---------------------------------------------------------------------------
# Identity
# ---------------------------------------------------------------------------
variable "entry_role_arn" {
  description = "ARN of the existing role the team signs in with (e.g. via SSO or an identity broker). The demo roles trust this role so you can 'Switch role' into them. The role itself is NOT modified."
  type        = string
}

variable "approver_session_names" {
  description = "Session names (as in 'aws sts get-caller-identity' -> assumed-role/<role>/<SESSION>, usually the user's email) of the people allowed to assume the approver role. Wildcards allowed."
  type        = list(string)

  validation {
    condition     = length(var.approver_session_names) > 0
    error_message = "List at least one approver session name."
  }
}

variable "permissions_boundary_arn" {
  description = "Optional IAM permissions boundary attached to every role this stack creates (some accounts require one)."
  type        = string
  default     = null
}

variable "enforce_separation_of_duties" {
  description = "If true, approver sessions cannot assume the requester/no-access roles, so nobody can approve their own request. Set false ONLY for a single-person rehearsal."
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# Network
# ---------------------------------------------------------------------------
variable "vpc_cidr" {
  description = "CIDR of the demo VPC."
  type        = string
  default     = "10.60.0.0/16"
}

variable "private_subnet_cidr" {
  description = "CIDR of the single private subnet (one AZ - demo)."
  type        = string
  default     = "10.60.1.0/24"
}

variable "interface_endpoints" {
  description = "Interface VPC endpoints to create. ec2messages is intentionally omitted (agent >= 3.3.40.0 uses ssmmessages)."
  type        = list(string)
  default     = ["ssm", "ssmmessages", "kms"]
}

# ---------------------------------------------------------------------------
# Compute
# ---------------------------------------------------------------------------
variable "linux_instance_type" {
  type    = string
  default = "t3.micro"
}

variable "windows_instance_type" {
  type    = string
  default = "t3.medium"
}

variable "windows_demo_username" {
  description = "Local Windows user created at first boot for Remote Desktop logins (member of 'Remote Desktop Users', not Administrators)."
  type        = string
  default     = "jitdemo"
}

variable "windows_demo_user_is_admin" {
  description = "Also add the demo user to the local Administrators group."
  type        = bool
  default     = false
}

variable "node_tags" {
  description = "Access-control tags per server. JIT policies are evaluated against these tags."
  type = object({
    linux      = map(string)
    windows    = map(string)
    windows_dc = map(string)
  })
  default = {
    linux      = { Environment = "nonprod", DomainController = "false" }
    windows    = { Environment = "prod", DomainController = "false" }
    windows_dc = { Environment = "prod", DomainController = "true" }
  }
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------
variable "log_transition_days" {
  description = "Days after which session logs and RDP recordings move to S3 Glacier Instant Retrieval."
  type        = number
  default     = 90
}

variable "log_expiration_days" {
  description = "Days after which session logs and RDP recordings are deleted."
  type        = number
  default     = 365
}

# ---------------------------------------------------------------------------
# Systems Manager / JIT
# ---------------------------------------------------------------------------
variable "manage_session_preferences" {
  description = "Manage the account/Region-wide Session Manager preferences document (SSM-SessionManagerRunShell). If it already exists, import it first (see README)."
  type        = bool
  default     = true
}

variable "session_kms_encryption" {
  description = "Encrypt session data with the demo KMS key. Applies to EVERY Session Manager session in this account/Region - other instances need kms:Decrypt on the key."
  type        = bool
  default     = true
}

variable "session_idle_timeout_minutes" {
  type    = number
  default = 15
}

variable "session_max_duration_minutes" {
  type    = number
  default = 60
}

variable "manual_approval_access_hours" {
  description = "How long access lasts after a manual approval (1-336 hours)."
  type        = number
  default     = 2

  validation {
    condition     = var.manual_approval_access_hours >= 1 && var.manual_approval_access_hours <= 336
    error_message = "Must be between 1 and 336 hours."
  }
}

variable "manual_approval_timeout_hours" {
  description = "How long an approver has to act on a request before it expires."
  type        = number
  default     = 24
}

variable "create_jit_policies" {
  description = "Create the JIT auto-approval and manual-approval policy documents (requires JIT node access to be enabled first)."
  type        = bool
  default     = true
}

variable "enable_rdp_recording" {
  description = "Configure RDP connection recording (requires JIT node access to be enabled first)."
  type        = bool
  default     = true
}
