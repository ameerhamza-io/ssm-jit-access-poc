variable "account_id" { type = string }
variable "region" { type = string }
variable "name" { type = string }
variable "kms_key_arn" { type = string }
variable "kms_key_id" { type = string }
variable "audit_bucket_name" { type = string }
variable "approver_role_name" { type = string }
variable "manage_session_preferences" { type = bool }
variable "session_kms_encryption" { type = bool }
variable "session_idle_timeout_minutes" { type = number }
variable "session_max_duration_minutes" { type = number }
variable "manual_approval_access_hours" { type = number }
variable "manual_approval_timeout_hours" { type = number }
variable "create_jit_policies" { type = bool }
variable "enable_rdp_recording" { type = bool }
variable "scripts_dir" { type = string }

locals {
  # Fixed name required by JIT for the (single) auto-approval policy.
  auto_approval_policy_name   = "SSM-JustInTimeAccessAutoApprovalPolicy"
  manual_approval_policy_name = "JIT-Demo-ProdManualApproval"
}

# ===========================================================================
# 1. Session Manager preferences (account + Region wide document).
#    Linux shell sessions are logged to S3; session data is KMS-encrypted.
# ===========================================================================
resource "aws_ssm_document" "session_preferences" {
  count = var.manage_session_preferences ? 1 : 0

  name            = "SSM-SessionManagerRunShell"
  document_type   = "Session"
  document_format = "JSON"

  content = jsonencode({
    schemaVersion = "1.0"
    description   = "Session Manager preferences (managed by Terraform - ssm-jit-access-poc)"
    sessionType   = "Standard_Stream"
    inputs = {
      s3BucketName                = var.audit_bucket_name
      s3KeyPrefix                 = "session-logs"
      s3EncryptionEnabled         = true
      cloudWatchLogGroupName      = ""
      cloudWatchEncryptionEnabled = true
      cloudWatchStreamingEnabled  = false
      kmsKeyId                    = var.session_kms_encryption ? var.kms_key_id : ""
      runAsEnabled                = false
      runAsDefaultUser            = ""
      idleSessionTimeout          = tostring(var.session_idle_timeout_minutes)
      maxSessionDuration          = tostring(var.session_max_duration_minutes)
      shellProfile = {
        windows = ""
        linux   = ""
      }
    }
  })
}

# ===========================================================================
# 2. JIT approval policies.
#
# Created with the AWS CLI (scripts/jit-document.sh) instead of aws_ssm_document,
# because the AWS provider cannot read these document types yet
# (hashicorp/terraform-provider-aws#45569 - DescribeDocumentPermission fails),
# which breaks plan/destroy. The script is idempotent (create or update) and
# deletes the document on destroy.
#
# Evaluation order in JIT: deny-access -> auto-approval -> manual approval.
# A node that matches no policy cannot be requested at all.
# ===========================================================================
locals {
  auto_approval_content = <<-EOT
    ---
    schemaVersion: '0.3'
    description: 'Auto-approve non-production nodes that are not domain controllers (managed by Terraform)'
    accessTokenRole: SSM-JustInTimeAccessTokenRole
    accessDuration: 3600
    AutoApprovalPolicyDocuments:
      - id: auto-approve-nonprod
        description: 'Environment=nonprod AND DomainController is not true'
        type: Cedar
        content: |
          permit (
              principal,
              action == AWS::SSM::Action::"getTokenForInstanceAccess",
              resource
          )
          when {
              resource.hasTag("Environment") &&
              resource.getTag("Environment") == "nonprod" &&
              !(resource.hasTag("DomainController") && resource.getTag("DomainController") == "true")
          };
  EOT

  manual_approval_content = <<-EOT
    ---
    schemaVersion: '0.3'
    description: 'Production nodes (Environment=prod) need approval from the approver role (managed by Terraform)'
    accessDuration: ${var.manual_approval_access_hours * 3600}
    accessTokenRole: SSM-JustInTimeAccessTokenRole
    targets:
      - Key: tag:Environment
        Values:
          - prod
    mainSteps:
      - name: ManualApproval
        action: aws:approve
        timeoutSeconds: ${var.manual_approval_timeout_hours * 3600}
        inputs:
          EnhancedApprovals:
            Approvers:
              - approver: ${var.approver_role_name}
                type: IamRole
          Message: 'Just-in-time access request for a production node. Review the reason, then approve or reject.'
          MinRequiredApprovals: 1
  EOT
}

resource "terraform_data" "auto_approval_policy" {
  count = var.create_jit_policies ? 1 : 0

  triggers_replace = sha256(local.auto_approval_content)

  input = {
    name    = local.auto_approval_policy_name
    type    = "AutoApprovalPolicy"
    region  = var.region
    script  = "${var.scripts_dir}/jit-document.sh"
    content = local.auto_approval_content
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = "\"${self.input.script}\" apply \"${self.input.name}\" \"${self.input.type}\" \"${self.input.region}\""
    environment = {
      DOC_CONTENT = self.input.content
    }
  }

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["bash", "-c"]
    command     = "\"${self.input.script}\" delete \"${self.input.name}\" \"${self.input.type}\" \"${self.input.region}\""
  }
}

resource "terraform_data" "manual_approval_policy" {
  count = var.create_jit_policies ? 1 : 0

  triggers_replace = sha256(local.manual_approval_content)

  input = {
    name    = local.manual_approval_policy_name
    type    = "ManualApprovalPolicy"
    region  = var.region
    script  = "${var.scripts_dir}/jit-document.sh"
    content = local.manual_approval_content
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = "\"${self.input.script}\" apply \"${self.input.name}\" \"${self.input.type}\" \"${self.input.region}\""
    environment = {
      DOC_CONTENT = self.input.content
    }
  }

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["bash", "-c"]
    command     = "\"${self.input.script}\" delete \"${self.input.name}\" \"${self.input.type}\" \"${self.input.region}\""
  }
}

# ===========================================================================
# 3. RDP connection recording (Fleet Manager Remote Desktop via JIT).
#    Uses the ssm-guiconnect API through the AWS CLI (no provider resource yet).
# ===========================================================================
resource "terraform_data" "rdp_recording" {
  count = var.enable_rdp_recording ? 1 : 0

  triggers_replace = [var.kms_key_arn, var.audit_bucket_name]

  input = {
    script  = "${var.scripts_dir}/rdp-recording.sh"
    region  = var.region
    bucket  = var.audit_bucket_name
    owner   = var.account_id
    kms_arn = var.kms_key_arn
  }

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    command     = "\"${self.input.script}\" apply \"${self.input.region}\" \"${self.input.bucket}\" \"${self.input.owner}\" \"${self.input.kms_arn}\""
  }

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["bash", "-c"]
    command     = "\"${self.input.script}\" delete \"${self.input.region}\""
  }
}

output "auto_approval_policy_name" { value = local.auto_approval_policy_name }
output "manual_approval_policy_name" { value = local.manual_approval_policy_name }
