locals {
  name = var.project_name
}

module "network" {
  source = "./modules/network"

  name                = local.name
  region              = var.region
  vpc_cidr            = var.vpc_cidr
  private_subnet_cidr = var.private_subnet_cidr
  interface_endpoints = var.interface_endpoints
}

module "logging" {
  source = "./modules/logging"

  name                = local.name
  account_id          = var.account_id
  region              = var.region
  log_transition_days = var.log_transition_days
  log_expiration_days = var.log_expiration_days
}

module "compute" {
  source = "./modules/compute"

  name                       = local.name
  region                     = var.region
  subnet_id                  = module.network.private_subnet_id
  security_group_id          = module.network.instance_security_group_id
  kms_key_arn                = module.logging.kms_key_arn
  audit_bucket_arn           = module.logging.bucket_arn
  linux_instance_type        = var.linux_instance_type
  windows_instance_type      = var.windows_instance_type
  windows_demo_username      = var.windows_demo_username
  windows_demo_user_is_admin = var.windows_demo_user_is_admin
  node_tags                  = var.node_tags
  permissions_boundary_arn   = var.permissions_boundary_arn

  # Instances must not boot before the VPC endpoints exist, otherwise the
  # SSM Agent cannot register and the Windows user-data cannot read its password.
  depends_on = [module.network]
}

module "iam" {
  source = "./modules/iam"

  name                         = local.name
  account_id                   = var.account_id
  region                       = var.region
  entry_role_arn               = var.entry_role_arn
  approver_session_names       = var.approver_session_names
  enforce_separation_of_duties = var.enforce_separation_of_duties
  permissions_boundary         = var.permissions_boundary_arn
  kms_key_arn                  = module.logging.kms_key_arn
  windows_password_parameter   = module.compute.windows_password_parameter
}

module "ssm_access" {
  source = "./modules/ssm-access"

  account_id                    = var.account_id
  region                        = var.region
  name                          = local.name
  kms_key_arn                   = module.logging.kms_key_arn
  kms_key_id                    = module.logging.kms_key_id
  audit_bucket_name             = module.logging.bucket_name
  approver_role_name            = module.iam.approver_role_name
  manage_session_preferences    = var.manage_session_preferences
  session_kms_encryption        = var.session_kms_encryption
  session_idle_timeout_minutes  = var.session_idle_timeout_minutes
  session_max_duration_minutes  = var.session_max_duration_minutes
  manual_approval_access_hours  = var.manual_approval_access_hours
  manual_approval_timeout_hours = var.manual_approval_timeout_hours
  create_jit_policies           = var.create_jit_policies
  enable_rdp_recording          = var.enable_rdp_recording
  scripts_dir                   = "${path.root}/scripts"

  depends_on = [module.logging]
}
