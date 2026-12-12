#!/usr/bin/env bash
# Read-only checks to run BEFORE the first deployment. Makes no changes.
#
# Usage: scripts/preflight.sh <account-id> <region> <entry-role-arn>
set -uo pipefail

account="${1:?account id required}"
region="${2:?region required}"
entry_role="${3:?entry role arn required}"

ok()   { printf '  [OK]   %s\n' "$*"; }
warn() { printf '  [WARN] %s\n' "$*"; }
info() { printf '  [INFO] %s\n' "$*"; }

echo "== 1. Credentials"
caller=$(aws sts get-caller-identity --output json 2>/dev/null) || { echo "  [FAIL] No valid AWS credentials (export credentials for the target account first)"; exit 1; }
caller_acct=$(jq -r .Account <<<"$caller"); caller_arn=$(jq -r .Arn <<<"$caller")
info "Caller: $caller_arn"
[[ "$caller_acct" == "$account" ]] && ok "Account matches $account" || { echo "  [FAIL] Credentials are for $caller_acct, expected $account"; exit 1; }

echo "== 1b. Region"
# Regions where the SSM unified console / JIT node access launched (AWS docs, 2025). Re-check the docs for newer Regions.
supported="us-east-1 us-east-2 us-west-1 us-west-2 ca-central-1 sa-east-1 ap-south-1 ap-northeast-1 ap-northeast-2 ap-southeast-1 ap-southeast-2 eu-central-1 eu-north-1 eu-west-1 eu-west-2 eu-west-3"
if [[ " $supported " == *" $region "* ]]; then
  ok "$region is in the documented unified console / JIT Region list"
else
  warn "$region is NOT in the documented unified console / JIT Region list - JIT will probably not be available there"
fi
optin=$(aws ec2 describe-regions --all-regions --region-names "$region" --query 'Regions[0].OptInStatus' --output text 2>/dev/null || echo "?")
case "$optin" in
  opt-in-not-required|opted-in) ok "Region is enabled for this account ($optin)" ;;
  not-opted-in) warn "$region is an opt-in Region that is NOT enabled for this account" ;;
  *) info "Could not read the Region opt-in status" ;;
esac
running=$(aws ec2 describe-instances --region "$region" --filters Name=instance-state-name,Values=pending,running,stopping,stopped \
          --query 'length(Reservations[].Instances[])' --output text 2>/dev/null || echo "?")
if [[ "$running" == "0" ]]; then ok "No other EC2 instances in $region"; else warn "$running EC2 instance(s) already exist in $region - account/Region-wide Session Manager preferences will apply to them too"; fi

echo "== 2. AWS Organizations"
if org=$(aws organizations describe-organization --output json 2>/dev/null); then
  info "Account is in organization $(jq -r .Organization.Id <<<"$org") (management account $(jq -r .Organization.MasterAccountId <<<"$org"))"
  info "SCPs may restrict IAM users, SSM or Quick Setup - if an apply fails with an explicit deny, check SCPs."
else
  info "Not in an organization, or no permission to check (either is fine for this POC)."
fi

echo "== 3. Systems Manager JIT node access"
if aws iam get-role --role-name SSM-JustInTimeAccessTokenRole >/dev/null 2>&1; then
  ok "SSM-JustInTimeAccessTokenRole exists (JIT node access looks enabled)"
else
  warn "SSM-JustInTimeAccessTokenRole not found - enable the unified console + JIT node access first (docs/bootstrap-runbook.md)"
fi
if aws ssm describe-document --name SSM-JustInTimeAccessAutoApprovalPolicy --region "$region" >/dev/null 2>&1; then
  warn "An auto-approval policy already exists - Terraform will UPDATE it (only one is allowed per account/Region)"
else
  ok "No existing auto-approval policy"
fi

echo "== 4. Session Manager preferences (account/Region wide)"
if aws ssm describe-document --name SSM-SessionManagerRunShell --region "$region" >/dev/null 2>&1; then
  warn "SSM-SessionManagerRunShell already exists. Before 'terraform apply' either import it:"
  warn "  terraform import 'module.ssm_access.aws_ssm_document.session_preferences[0]' SSM-SessionManagerRunShell"
  warn "or set manage_session_preferences = false. Current content:"
  aws ssm get-document --name SSM-SessionManagerRunShell --region "$region" --query Content --output text | sed 's/^/           /'
else
  ok "SSM-SessionManagerRunShell does not exist yet - Terraform will create it"
fi
count=$(aws ssm describe-instance-information --region "$region" --query 'length(InstanceInformationList)' --output text 2>/dev/null || echo "?")
info "Managed nodes already in $region: $count"
[[ "$count" != "0" && "$count" != "?" ]] && warn "Session preferences (S3 logging + KMS encryption) will also apply to those nodes' sessions. Set session_kms_encryption = false if that is a problem."

echo "== 5. RDP recording"
if prefs=$(aws ssm-guiconnect get-connection-recording-preferences --region "$region" --output json 2>/dev/null); then
  info "Existing recording preferences: $(jq -c . <<<"$prefs")"
else
  ok "No recording preferences configured yet"
fi

echo "== 6. Entry role can switch into the demo roles"
info "Entry role: $entry_role"
if sim=$(aws iam simulate-principal-policy --policy-source-arn "$entry_role" --action-names sts:AssumeRole \
          --resource-arns "arn:aws:iam::$account:role/JIT-Demo-Requester" --output json 2>/dev/null); then
  decision=$(jq -r '.EvaluationResults[0].EvalDecision' <<<"$sim")
  if [[ "$decision" == "allowed" ]]; then
    ok "Entry role's own policies allow sts:AssumeRole on the demo roles"
  else
    warn "Entry role's policies return '$decision' for sts:AssumeRole. In the same account the demo roles' trust policy"
    warn "names the entry role explicitly, which is normally sufficient - verify with 'Switch role' after apply."
  fi
else
  info "Could not simulate (no iam:SimulatePrincipalPolicy permission) - verify with 'Switch role' after apply."
fi

echo "== 7. CloudTrail"
trails=$(aws cloudtrail describe-trails --region "$region" --query 'trailList[].[Name,IsMultiRegionTrail,HomeRegion]' --output text 2>/dev/null)
if [[ -n "$trails" ]]; then info "Existing trails:"; sed 's/^/           /' <<<"$trails"; else info "No trails - CloudTrail Event history (90 days) still shows all API calls for the demo."; fi

echo "== 8. Tools"
command -v terraform >/dev/null && ok "terraform $(terraform version -json | jq -r .terraform_version)" || warn "terraform not found"
aws --version 2>&1 | grep -q "aws-cli/2" && ok "$(aws --version 2>&1 | cut -d' ' -f1)" || warn "AWS CLI v2 required"
aws ssm-guiconnect help >/dev/null 2>&1 && ok "AWS CLI supports ssm-guiconnect" || warn "Upgrade AWS CLI - ssm-guiconnect commands missing"
echo "== 9. Permissions of the current identity"
"$(dirname "$0")/check-permissions.sh" "$account" "$region" || warn "Some required permissions are missing - see the table above"
echo "Done."
