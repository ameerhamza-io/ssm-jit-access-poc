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

output "approver_console_signin_url" {
  description = "Console sign-in URL for the approver IAM user."
  value       = "https://${var.account_id}.signin.aws.amazon.com/console"
}

output "approver_user_name" {
  value = module.iam.approver_user_name
}

output "approver_initial_password" {
  description = "One-time password for the approver user (must be changed at first sign-in). Read with: terraform output -raw approver_initial_password"
  value       = module.iam.approver_initial_password
  sensitive   = true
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
