output "instances" {
  description = "Demo servers and their access-control tags."
  value       = module.compute.instances
}

output "audit_bucket" {
  description = "S3 bucket holding session logs and RDP recordings."
  value       = module.logging.bucket_name
}

output "kms_key_arn" {
  value = module.logging.kms_key_arn
}

output "switch_role_urls" {
  description = "Open while signed in to the console to switch into a demo role."
  value       = module.iam.switch_role_urls
}

output "approver_role_arn" {
  description = "Only the sessions listed in approver_session_names can switch into this role."
  value       = module.iam.approver_role_arn
}

output "windows_demo_username" {
  value = var.windows_demo_username
}

output "windows_password_parameter" {
  description = "SSM parameter holding the Windows demo user's password."
  value       = module.compute.windows_password_parameter
}

output "windows_password_command" {
  description = "Command to read the Windows demo user's password."
  value       = "aws ssm get-parameter --name ${module.compute.windows_password_parameter} --with-decryption --query Parameter.Value --output text --region ${var.region}"
}

output "manual_approval_policy_name" {
  value = module.ssm_access.manual_approval_policy_name
}
