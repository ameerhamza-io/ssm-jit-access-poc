variable "name" { type = string }
variable "account_id" { type = string }
variable "region" { type = string }
variable "entry_role_arn" { type = string }
variable "approver_user_name" { type = string }
variable "approver_require_mfa" { type = bool }
variable "kms_key_arn" { type = string }
variable "permissions_boundary" {
  type    = string
  default = null
}

locals {
  requester_role_name = "JIT-Demo-Requester"
  noaccess_role_name  = "JIT-Demo-NoAccess"
  approver_role_name  = "JIT-Demo-Approver"
}

# ===========================================================================
# Trust: the team's existing console role (e.g. via SSO or an identity broker) can "Switch role"
# into the Requester and NoAccess roles. The existing role is NOT modified.
# sts:SetSourceIdentity / sts:TagSession are allowed so that role chaining keeps
# working if the entry session carries a source identity or session tags.
# ===========================================================================
data "aws_iam_policy_document" "trust_entry_role" {
  statement {
    actions = ["sts:AssumeRole", "sts:SetSourceIdentity", "sts:TagSession"]
    principals {
      type        = "AWS"
      identifiers = [var.entry_role_arn]
    }
  }
}

# Baseline "can use the account" permissions, identical for Requester and NoAccess,
# so the ONLY difference between them is the JIT permission set.
locals {
  baseline_policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# ===========================================================================
# JIT requester permissions (from the AWS JIT node access setup guide, plus the
# Fleet Manager Remote Desktop / RDP recording connection permissions).
# Deliberately NO ssm:StartSession - sessions are only possible with a JIT token.
# ===========================================================================
data "aws_iam_policy_document" "jit_requester" {
  statement {
    sid       = "AllowJITNAOperations"
    actions   = ["ssm:StartAccessRequest", "ssm:GetAccessToken"]
    resources = ["*"]
  }
  statement {
    sid       = "AllowOpsItemCreationAndRetrieval"
    actions   = ["ssm:CreateOpsItem", "ssm:GetOpsItem"]
    resources = ["arn:aws:ssm:*:*:opsitem/*"]
  }
  statement {
    sid       = "AllowListAccessRequests"
    actions   = ["ssm:DescribeOpsItems", "ssm:GetOpsSummary", "ssm:ListOpsItemEvents", "ssm:DescribeSessions"]
    resources = ["*"]
  }
  statement {
    sid       = "RequestManualApprovals"
    actions   = ["ssm:StartAutomationExecution"]
    resources = ["arn:aws:ssm:*:*:document/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:DocumentType"
      values   = ["ManualApprovalPolicy"]
    }
  }
  statement {
    sid       = "StartManualApprovalsAutomationExecution"
    actions   = ["ssm:StartAutomationExecution"]
    resources = ["arn:aws:ssm:*:*:automation-execution/*"]
  }
  statement {
    sid       = "CancelAccessRequestManualApproval"
    actions   = ["ssm:StopAutomationExecution"]
    resources = ["arn:aws:ssm:*:*:automation-execution/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/SystemsManagerJustInTimeNodeAccessManaged"
      values   = ["true"]
    }
  }
  statement {
    sid       = "DescribeEC2Instances"
    actions   = ["ec2:DescribeInstances", "ec2:DescribeTags"]
    resources = ["*"]
  }
  statement {
    sid       = "AllowListSSMManagedNodesAndTags"
    actions   = ["ssm:DescribeInstanceInformation", "ssm:ListTagsForResource"]
    resources = ["*"]
  }
  statement {
    sid = "QuickSetupConfigurationManagers"
    actions = [
      "ssm-quicksetup:ListConfigurationManagers",
      "ssm-quicksetup:GetConfigurationManager",
      "ssm-quicksetup:ListConfigurations",
      "ssm-quicksetup:ListQuickSetupTypes",
      "ssm-quicksetup:GetConfiguration",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "AllowSessionManagerOperations"
    actions   = ["ssm:DescribeSessions", "ssm:GetConnectionStatus"]
    resources = ["*"]
  }
  statement {
    sid = "AllowRDPOperations"
    actions = [
      "ssm-guiconnect:ListConnections",
      "ssm-guiconnect:StartConnection",
      "ssm-guiconnect:GetConnection",
      "ssm-guiconnect:CancelConnection",
      "ssm:GetConnectionStatus",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "AllowRecordingAndSessionKeyUse"
    actions   = ["kms:CreateGrant", "kms:GenerateDataKey"]
    resources = [var.kms_key_arn]
  }
  statement {
    sid = "QuickSetupDeployments"
    actions = [
      "cloudformation:ListStacks",
      "cloudformation:DescribeStacks",
      "organizations:DescribeOrganization",
      "organizations:ListDelegatedAdministrators",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "AllowSsmJitnaPoliciesReadOnly"
    actions   = ["ssm:GetDocument", "ssm:DescribeDocument"]
    resources = ["arn:aws:ssm:*:${var.account_id}:document/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:DocumentType"
      values   = ["ManualApprovalPolicy", "AutoApprovalPolicy"]
    }
  }
  statement {
    sid       = "AllowSsmJitnaPoliciesListOperations"
    actions   = ["ssm:ListDocuments", "ssm:ListDocumentVersions"]
    resources = ["*"]
  }
  statement {
    sid       = "ExploreNodes"
    actions   = ["ssm:ListNodesSummary", "ssm:ListNodes", "ssm:DescribeInstanceProperties"]
    resources = ["*"]
  }
  statement {
    sid = "IdentityStorePermissions"
    actions = [
      "sso:DescribeRegisteredRegions",
      "sso:ListDirectoryAssociations",
      "identitystore:GetUserId",
      "identitystore:DescribeUser",
      "identitystore:DescribeGroup",
    ]
    resources = ["*"]
  }
}

# ===========================================================================
# JIT approver permissions (from the AWS JIT node access setup guide).
# ===========================================================================
data "aws_iam_policy_document" "jit_approver" {
  statement {
    sid       = "AllowAccessRequestDescriptions"
    actions   = ["ssm:DescribeOpsItems", "ssm:GetOpsSummary", "ssm:ListOpsItemEvents"]
    resources = ["*"]
  }
  statement {
    sid       = "AllowGetSpecificAccessRequest"
    actions   = ["ssm:GetOpsItem"]
    resources = ["arn:aws:ssm:${var.region}:${var.account_id}:opsitem/*"]
  }
  statement {
    sid       = "AllowApprovalRejectionSignal"
    actions   = ["ssm:SendAutomationSignal"]
    resources = ["arn:aws:ssm:*:*:automation-execution/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/SystemsManagerJustInTimeNodeAccessManaged"
      values   = ["true"]
    }
  }
  statement {
    sid = "QuickSetupConfigurationManagers"
    actions = [
      "ssm-quicksetup:ListConfigurationManagers",
      "ssm-quicksetup:ListConfigurations",
      "ssm-quicksetup:GetConfigurationManager",
      "ssm-quicksetup:ListQuickSetupTypes",
      "ssm-quicksetup:GetConfiguration",
    ]
    resources = ["*"]
  }
  statement {
    sid = "QuickSetupDeployments"
    actions = [
      "cloudformation:ListStacks",
      "cloudformation:DescribeStacks",
      "organizations:DescribeOrganization",
      "organizations:ListDelegatedAdministrators",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "AllowSsmJitnaPoliciesReadOnly"
    actions   = ["ssm:GetDocument", "ssm:DescribeDocument"]
    resources = ["arn:aws:ssm:${var.region}:${var.account_id}:document/*"]
    condition {
      test     = "StringEquals"
      variable = "ssm:DocumentType"
      values   = ["ManualApprovalPolicy", "AutoApprovalPolicy"]
    }
  }
  statement {
    sid       = "AllowSsmJitnaPoliciesListOperations"
    actions   = ["ssm:ListDocuments", "ssm:ListDocumentVersions"]
    resources = ["*"]
  }
  statement {
    sid = "IDCPermissions"
    actions = [
      "sso:DescribeRegisteredRegions",
      "sso:ListDirectoryAssociations",
      "identitystore:GetUserId",
      "identitystore:DescribeUser",
      "identitystore:DescribeGroup",
      "identitystore:ListGroupMembershipsForMember",
    ]
    resources = ["*"]
  }
}

# Belt and braces for the negative test: even if a future baseline policy grants
# something broader, the NoAccess role can never request, approve or open sessions.
data "aws_iam_policy_document" "deny_node_access" {
  statement {
    sid    = "DenyAllNodeAccessPaths"
    effect = "Deny"
    actions = [
      "ssm:StartAccessRequest",
      "ssm:GetAccessToken",
      "ssm:StartSession",
      "ssm:SendAutomationSignal",
      "ssm-guiconnect:StartConnection",
    ]
    resources = ["*"]
  }
}

# ===========================================================================
# Roles
# ===========================================================================
resource "aws_iam_role" "requester" {
  name                 = local.requester_role_name
  description          = "JIT demo - engineer who can REQUEST node access (no standing session access)"
  assume_role_policy   = data.aws_iam_policy_document.trust_entry_role.json
  max_session_duration = 3600
  permissions_boundary = var.permissions_boundary
}

resource "aws_iam_role_policy_attachment" "requester_baseline" {
  role       = aws_iam_role.requester.name
  policy_arn = local.baseline_policy_arn
}

resource "aws_iam_role_policy" "requester_jit" {
  name   = "jit-node-access-requester"
  role   = aws_iam_role.requester.name
  policy = data.aws_iam_policy_document.jit_requester.json
}

resource "aws_iam_role" "noaccess" {
  name                 = local.noaccess_role_name
  description          = "JIT demo - same account access as the requester but WITHOUT JIT permissions"
  assume_role_policy   = data.aws_iam_policy_document.trust_entry_role.json
  max_session_duration = 3600
  permissions_boundary = var.permissions_boundary
}

resource "aws_iam_role_policy_attachment" "noaccess_baseline" {
  role       = aws_iam_role.noaccess.name
  policy_arn = local.baseline_policy_arn
}

resource "aws_iam_role_policy" "noaccess_deny" {
  name   = "deny-node-access"
  role   = aws_iam_role.noaccess.name
  policy = data.aws_iam_policy_document.deny_node_access.json
}

# ---------------------------------------------------------------------------
# Approver: a dedicated IAM user is the ONLY principal that can assume the
# approver role, so nobody signed in through the team role can approve
# their own request (separation of duties).
# ---------------------------------------------------------------------------
resource "aws_iam_user" "approver" {
  name                 = var.approver_user_name
  force_destroy        = true
  permissions_boundary = var.permissions_boundary
}

resource "aws_iam_user_login_profile" "approver" {
  user                    = aws_iam_user.approver.name
  password_reset_required = true

  lifecycle {
    ignore_changes = [password_reset_required, password_length]
  }
}

data "aws_iam_policy_document" "trust_approver_user" {
  statement {
    actions = ["sts:AssumeRole", "sts:SetSourceIdentity"]
    principals {
      type        = "AWS"
      identifiers = [aws_iam_user.approver.arn]
    }
    dynamic "condition" {
      for_each = var.approver_require_mfa ? [1] : []
      content {
        test     = "Bool"
        variable = "aws:MultiFactorAuthPresent"
        values   = ["true"]
      }
    }
  }
}

resource "aws_iam_role" "approver" {
  name                 = local.approver_role_name
  description          = "JIT demo - approves or rejects access requests to production nodes"
  assume_role_policy   = data.aws_iam_policy_document.trust_approver_user.json
  max_session_duration = 3600
  permissions_boundary = var.permissions_boundary
}

resource "aws_iam_role_policy_attachment" "approver_baseline" {
  role       = aws_iam_role.approver.name
  policy_arn = local.baseline_policy_arn
}

resource "aws_iam_role_policy" "approver_jit" {
  name   = "jit-node-access-approver"
  role   = aws_iam_role.approver.name
  policy = data.aws_iam_policy_document.jit_approver.json
}

# The approver user can: change its own password, manage its own MFA device,
# and assume the approver role. Nothing else.
data "aws_iam_policy_document" "approver_user" {
  statement {
    sid       = "AssumeApproverRole"
    actions   = ["sts:AssumeRole"]
    resources = [aws_iam_role.approver.arn]
  }
  statement {
    sid = "ManageOwnPasswordAndMFA"
    actions = [
      "iam:GetUser",
      "iam:ChangePassword",
      "iam:GetLoginProfile",
      "iam:ListMFADevices",
      "iam:CreateVirtualMFADevice",
      "iam:EnableMFADevice",
      "iam:ResyncMFADevice",
      "iam:DeleteVirtualMFADevice",
      "iam:DeactivateMFADevice",
    ]
    resources = [
      aws_iam_user.approver.arn,
      "arn:aws:iam::${var.account_id}:mfa/*",
    ]
  }
  statement {
    sid       = "ReadAccountPasswordPolicyAndMFAList"
    actions   = ["iam:GetAccountPasswordPolicy", "iam:ListVirtualMFADevices", "iam:GetAccountSummary"]
    resources = ["*"]
  }
}

resource "aws_iam_user_policy" "approver_user" {
  name   = "assume-approver-role-and-self-manage"
  user   = aws_iam_user.approver.name
  policy = data.aws_iam_policy_document.approver_user.json
}

locals {
  switch_url = "https://signin.aws.amazon.com/switchrole?account=${var.account_id}&roleName="
}

output "requester_role_arn" { value = aws_iam_role.requester.arn }
output "noaccess_role_arn" { value = aws_iam_role.noaccess.arn }
output "approver_role_arn" { value = aws_iam_role.approver.arn }
output "approver_role_name" { value = aws_iam_role.approver.name }
output "approver_user_name" { value = aws_iam_user.approver.name }
output "approver_initial_password" {
  value     = aws_iam_user_login_profile.approver.password
  sensitive = true
}
output "switch_role_urls" {
  value = {
    requester = "${local.switch_url}${aws_iam_role.requester.name}&displayName=JIT-Requester"
    noaccess  = "${local.switch_url}${aws_iam_role.noaccess.name}&displayName=JIT-NoAccess"
    approver  = "${local.switch_url}${aws_iam_role.approver.name}&displayName=JIT-Approver (sign in as ${aws_iam_user.approver.name} first)"
  }
}
