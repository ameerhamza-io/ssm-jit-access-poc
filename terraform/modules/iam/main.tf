variable "name" { type = string }
variable "account_id" { type = string }
variable "region" { type = string }
variable "entry_role_arn" { type = string }
variable "approver_session_names" { type = list(string) }
variable "enforce_separation_of_duties" { type = bool }
variable "kms_key_arn" { type = string }
variable "windows_password_parameter" {
  description = "Name of the SecureString holding the Windows demo user's password; requesters may read it."
  type        = string
}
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
# Trust
# Everyone signs in with the team's existing console role (SSO / identity broker)
# and then uses "Switch role". That role is NOT modified.
#
# An assumed-role session is identified by aws:userid = "<role-unique-id>:<session-name>"
# (the session name is typically the user's email). We use it to separate duties:
#   - JIT-Demo-Approver trusts ONLY the sessions listed in approver_session_names
#   - JIT-Demo-Requester / NoAccess trust every other session of the team role and,
#     when enforce_separation_of_duties = true, REFUSE the approver sessions
# => nobody can approve their own request.
#
# sts:SetSourceIdentity / sts:TagSession keep role chaining working if the entry
# session carries a source identity or session tags.
# ===========================================================================
data "aws_iam_role" "entry" {
  name = element(split("/", var.entry_role_arn), length(split("/", var.entry_role_arn)) - 1)
}

locals {
  approver_userids = [for n in var.approver_session_names : "${data.aws_iam_role.entry.unique_id}:${n}"]
}

data "aws_iam_policy_document" "trust_entry_role" {
  statement {
    actions = ["sts:AssumeRole", "sts:SetSourceIdentity", "sts:TagSession"]
    principals {
      type        = "AWS"
      identifiers = [var.entry_role_arn]
    }
    dynamic "condition" {
      for_each = var.enforce_separation_of_duties ? [1] : []
      content {
        test     = "StringNotLike"
        variable = "aws:userid"
        values   = local.approver_userids
      }
    }
  }
}

data "aws_iam_policy_document" "trust_approver" {
  statement {
    actions = ["sts:AssumeRole", "sts:SetSourceIdentity", "sts:TagSession"]
    principals {
      type        = "AWS"
      identifiers = [var.entry_role_arn]
    }
    condition {
      test     = "StringLike"
      variable = "aws:userid"
      values   = local.approver_userids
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
  # The Windows demo user's password. Reading it grants nothing on its own: the
  # servers have no inbound path, so RDP is only possible after JIT approval.
  statement {
    sid       = "ReadWindowsDemoPassword"
    actions   = ["ssm:GetParameter", "ssm:GetParameters"]
    resources = ["arn:aws:ssm:${var.region}:${var.account_id}:parameter${var.windows_password_parameter}"]
  }
  statement {
    sid       = "DecryptWindowsDemoPasswordViaParameterStore"
    actions   = ["kms:Decrypt"]
    resources = [var.kms_key_arn]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "kms:EncryptionContext:PARAMETER_ARN"
      values   = ["arn:aws:ssm:${var.region}:${var.account_id}:parameter${var.windows_password_parameter}"]
    }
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
# Approver role: assumable only by the named approver session(s).
# ---------------------------------------------------------------------------
resource "aws_iam_role" "approver" {
  name                 = local.approver_role_name
  description          = "JIT demo - approves or rejects access requests to production nodes"
  assume_role_policy   = data.aws_iam_policy_document.trust_approver.json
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

locals {
  switch_url = "https://signin.aws.amazon.com/switchrole?account=${var.account_id}&roleName="
}

output "requester_role_arn" { value = aws_iam_role.requester.arn }
output "noaccess_role_arn" { value = aws_iam_role.noaccess.arn }
output "approver_role_arn" { value = aws_iam_role.approver.arn }
output "approver_role_name" { value = aws_iam_role.approver.name }
output "switch_role_urls" {
  value = {
    requester = "${local.switch_url}${aws_iam_role.requester.name}&displayName=JIT-Requester"
    noaccess  = "${local.switch_url}${aws_iam_role.noaccess.name}&displayName=JIT-NoAccess"
    approver  = "${local.switch_url}${aws_iam_role.approver.name}&displayName=JIT-Approver"
  }
}
