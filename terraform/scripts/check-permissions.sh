#!/usr/bin/env bash
# Check that the identity you are running Terraform as has every permission this
# stack needs. Read-only: uses the IAM policy simulator (iam:SimulatePrincipalPolicy).
#
# The simulator evaluates ALL identity policies of the caller (inline + managed),
# its permissions boundary and - if the account is in AWS Organizations - SCPs.
# It does NOT evaluate session policies or resource-based policies (e.g. KMS key
# policies that this stack creates itself), so treat "allowed" as "very likely OK".
#
# Usage: scripts/check-permissions.sh <account-id> <region> [project-name] [principal-arn]
#   principal-arn defaults to the role/user behind the current credentials.
#
# Exit code: 0 = everything allowed, 1 = something is missing, 2 = could not run.
set -uo pipefail

account="${1:?account id required}"
region="${2:?region required}"
name="${3:-jit-demo}"
principal="${4:-}"

command -v jq >/dev/null || { echo "jq is required"; exit 2; }

# ---------------------------------------------------------------------------
# Resolve the principal (assumed-role session -> IAM role ARN incl. path)
# ---------------------------------------------------------------------------
if [[ -z "$principal" ]]; then
  caller_arn=$(aws sts get-caller-identity --query Arn --output text 2>/dev/null) \
    || { echo "No valid AWS credentials."; exit 2; }
  if [[ "$caller_arn" == *":assumed-role/"* ]]; then
    role_name=$(cut -d/ -f2 <<<"$caller_arn")
    principal=$(aws iam get-role --role-name "$role_name" --query Role.Arn --output text 2>/dev/null) \
      || { echo "Cannot read role $role_name (need iam:GetRole)."; exit 2; }
  else
    principal="$caller_arn"
  fi
fi
echo "Principal : $principal"
echo "Account   : $account   Region: $region   Prefix: $name"
echo

# ---------------------------------------------------------------------------
# Checks: "group | context | resource-arn | actions..."
#   context: none | region | global | passrole | doc:<DocumentType>
# Resource ARNs use the names the stack will create, so resource-scoped
# policies are evaluated realistically.
# ---------------------------------------------------------------------------
A="$account"; R="$region"; N="$name"
checks=$(cat <<EOF
Identity|global|*|sts:GetCallerIdentity iam:GetRole iam:SimulatePrincipalPolicy
State bucket|region|arn:aws:s3:::${N}-tfstate-${A}-${R}|s3:CreateBucket s3:DeleteBucket s3:ListBucket s3:ListBucketVersions s3:GetBucketPolicy s3:PutBucketPolicy s3:DeleteBucketPolicy s3:GetBucketVersioning s3:PutBucketVersioning s3:GetEncryptionConfiguration s3:PutEncryptionConfiguration s3:GetBucketPublicAccessBlock s3:PutBucketPublicAccessBlock s3:GetBucketOwnershipControls s3:PutBucketOwnershipControls s3:GetBucketTagging s3:PutBucketTagging s3:GetBucketAcl s3:GetBucketCORS s3:GetBucketWebsite s3:GetBucketLogging s3:GetAccelerateConfiguration s3:GetBucketRequestPayment s3:GetReplicationConfiguration s3:GetBucketObjectLockConfiguration s3:GetLifecycleConfiguration
State objects|region|arn:aws:s3:::${N}-tfstate-${A}-${R}/*|s3:GetObject s3:PutObject s3:DeleteObject
Audit bucket|region|arn:aws:s3:::${N}-audit-${A}-${R}|s3:CreateBucket s3:DeleteBucket s3:ListBucket s3:ListBucketVersions s3:GetBucketPolicy s3:PutBucketPolicy s3:DeleteBucketPolicy s3:GetBucketVersioning s3:PutBucketVersioning s3:GetEncryptionConfiguration s3:PutEncryptionConfiguration s3:GetBucketPublicAccessBlock s3:PutBucketPublicAccessBlock s3:GetBucketOwnershipControls s3:PutBucketOwnershipControls s3:GetLifecycleConfiguration s3:PutLifecycleConfiguration s3:GetBucketTagging s3:PutBucketTagging s3:GetBucketAcl s3:GetBucketCORS s3:GetBucketWebsite s3:GetBucketLogging s3:GetAccelerateConfiguration s3:GetBucketRequestPayment s3:GetReplicationConfiguration s3:GetBucketObjectLockConfiguration
Audit objects (destroy)|region|arn:aws:s3:::${N}-audit-${A}-${R}/*|s3:DeleteObject s3:DeleteObjectVersion
KMS create|region|*|kms:CreateKey kms:ListAliases
KMS key|region|arn:aws:kms:${R}:${A}:key/*|kms:DescribeKey kms:GetKeyPolicy kms:PutKeyPolicy kms:GetKeyRotationStatus kms:EnableKeyRotation kms:ListResourceTags kms:TagResource kms:UntagResource kms:ScheduleKeyDeletion kms:Encrypt kms:Decrypt kms:GenerateDataKey kms:CreateGrant
KMS alias|region|arn:aws:kms:${R}:${A}:alias/${N}|kms:CreateAlias kms:DeleteAlias kms:UpdateAlias
EC2 / VPC|region|*|ec2:CreateVpc ec2:DeleteVpc ec2:ModifyVpcAttribute ec2:DescribeVpcs ec2:DescribeVpcAttribute ec2:CreateSubnet ec2:DeleteSubnet ec2:DescribeSubnets ec2:CreateRouteTable ec2:DeleteRouteTable ec2:AssociateRouteTable ec2:DisassociateRouteTable ec2:DescribeRouteTables ec2:CreateSecurityGroup ec2:DeleteSecurityGroup ec2:DescribeSecurityGroups ec2:DescribeSecurityGroupRules ec2:AuthorizeSecurityGroupIngress ec2:AuthorizeSecurityGroupEgress ec2:RevokeSecurityGroupIngress ec2:RevokeSecurityGroupEgress ec2:CreateVpcEndpoint ec2:ModifyVpcEndpoint ec2:DeleteVpcEndpoints ec2:DescribeVpcEndpoints ec2:DescribePrefixLists ec2:DescribeAvailabilityZones ec2:DescribeNetworkAcls ec2:DescribeNetworkInterfaces ec2:CreateTags ec2:DeleteTags
EC2 instances|region|*|ec2:RunInstances ec2:TerminateInstances ec2:StopInstances ec2:StartInstances ec2:DescribeInstances ec2:DescribeInstanceAttribute ec2:DescribeInstanceTypes ec2:DescribeImages ec2:DescribeVolumes ec2:DescribeInstanceCreditSpecifications ec2:ModifyInstanceAttribute ec2:ModifyInstanceMetadataOptions ec2:DescribeRegions
IAM roles|global|arn:aws:iam::${A}:role/JIT-Demo-Requester|iam:CreateRole iam:DeleteRole iam:GetRole iam:TagRole iam:UntagRole iam:UpdateRole iam:UpdateAssumeRolePolicy iam:PutRolePolicy iam:GetRolePolicy iam:DeleteRolePolicy iam:ListRolePolicies iam:AttachRolePolicy iam:DetachRolePolicy iam:ListAttachedRolePolicies iam:ListInstanceProfilesForRole iam:PutRolePermissionsBoundary
IAM instance roles|global|arn:aws:iam::${A}:role/${N}-linux-instance|iam:CreateRole iam:DeleteRole iam:GetRole iam:PutRolePolicy iam:DeleteRolePolicy iam:AttachRolePolicy iam:DetachRolePolicy iam:ListAttachedRolePolicies iam:ListRolePolicies iam:ListInstanceProfilesForRole
IAM PassRole to EC2|passrole|arn:aws:iam::${A}:role/${N}-linux-instance|iam:PassRole
IAM instance profiles|global|arn:aws:iam::${A}:instance-profile/${N}-linux-instance|iam:CreateInstanceProfile iam:DeleteInstanceProfile iam:GetInstanceProfile iam:AddRoleToInstanceProfile iam:RemoveRoleFromInstanceProfile iam:TagInstanceProfile
IAM approver user|global|arn:aws:iam::${A}:user/jit-demo-approver|iam:CreateUser iam:DeleteUser iam:GetUser iam:TagUser iam:PutUserPolicy iam:GetUserPolicy iam:DeleteUserPolicy iam:ListUserPolicies iam:ListAttachedUserPolicies iam:CreateLoginProfile iam:GetLoginProfile iam:DeleteLoginProfile iam:ListAccessKeys iam:ListMFADevices iam:ListSigningCertificates iam:ListSSHPublicKeys iam:ListServiceSpecificCredentials iam:ListGroupsForUser iam:DeactivateMFADevice iam:PutUserPermissionsBoundary
IAM read (preflight)|global|arn:aws:iam::${A}:role/SSM-JustInTimeAccessTokenRole|iam:GetRole
SSM public AMI params|region|arn:aws:ssm:${R}::parameter/aws/service/*|ssm:GetParameter ssm:GetParameters
SSM parameter|region|arn:aws:ssm:${R}:${A}:parameter/${N}/windows/jitdemo/password|ssm:PutParameter ssm:GetParameter ssm:GetParameters ssm:DeleteParameter ssm:AddTagsToResource ssm:ListTagsForResource
SSM parameter list|region|*|ssm:DescribeParameters ssm:DescribeInstanceInformation
Session preferences doc|doc:Session|arn:aws:ssm:${R}:${A}:document/SSM-SessionManagerRunShell|ssm:CreateDocument ssm:UpdateDocument ssm:DeleteDocument ssm:DescribeDocument ssm:GetDocument ssm:DescribeDocumentPermission ssm:UpdateDocumentDefaultVersion ssm:ListTagsForResource
JIT auto-approval policy|doc:AutoApprovalPolicy|arn:aws:ssm:${R}:${A}:document/SSM-JustInTimeAccessAutoApprovalPolicy|ssm:CreateDocument ssm:UpdateDocument ssm:DeleteDocument ssm:DescribeDocument ssm:GetDocument ssm:UpdateDocumentDefaultVersion
JIT manual-approval policy|doc:ManualApprovalPolicy|arn:aws:ssm:${R}:${A}:document/JIT-Demo-ProdManualApproval|ssm:CreateDocument ssm:UpdateDocument ssm:DeleteDocument ssm:DescribeDocument ssm:GetDocument ssm:UpdateDocumentDefaultVersion
RDP recording prefs|region|*|ssm-guiconnect:UpdateConnectionRecordingPreferences ssm-guiconnect:GetConnectionRecordingPreferences ssm-guiconnect:DeleteConnectionRecordingPreferences
Console bootstrap (approx.)|region|*|ssm-quicksetup:CreateConfigurationManager ssm-quicksetup:GetConfigurationManager ssm-quicksetup:ListConfigurationManagers cloudformation:CreateStack cloudformation:DescribeStacks ssm:UpdateServiceSetting ssm:GetServiceSetting iam:CreateServiceLinkedRole lambda:CreateFunction
EOF
)

context_args() {
  case "$1" in
    none)    ;;
    global)  echo "--context-entries ContextKeyName=aws:RequestedRegion,ContextKeyValues=us-east-1,ContextKeyType=string" ;;
    region)  echo "--context-entries ContextKeyName=aws:RequestedRegion,ContextKeyValues=${region},ContextKeyType=string" ;;
    passrole) echo "--context-entries ContextKeyName=aws:RequestedRegion,ContextKeyValues=us-east-1,ContextKeyType=string ContextKeyName=iam:PassedToService,ContextKeyValues=ec2.amazonaws.com,ContextKeyType=string" ;;
    doc:*)   echo "--context-entries ContextKeyName=aws:RequestedRegion,ContextKeyValues=${region},ContextKeyType=string ContextKeyName=ssm:DocumentType,ContextKeyValues=${1#doc:},ContextKeyType=string" ;;
  esac
}

missing=0; total=0; failed_groups=()
printf '%-28s %-52s %s\n' "GROUP" "ACTION" "RESULT"
printf '%-28s %-52s %s\n' "-----" "------" "------"

while IFS='|' read -r group ctx resource actions; do
  [[ -z "$group" ]] && continue
  # shellcheck disable=SC2046,SC2086
  out=$(aws iam simulate-principal-policy --policy-source-arn "$principal" \
          --action-names $actions --resource-arns "$resource" \
          $(context_args "$ctx") --output json 2>&1) || {
    echo "  [ERROR] $group: simulation failed: $(head -1 <<<"$out")"
    failed_groups+=("$group"); continue; }

  while IFS=$'\t' read -r action decision org pb denysrc missingctx; do
    total=$((total+1))
    if [[ "$decision" == "allowed" ]]; then
      printf '%-28s %-52s %s\n' "$group" "$action" "OK"
      continue
    fi
    missing=$((missing+1))
    reason="not granted by any identity policy"
    [[ "$decision" == "explicitDeny" ]] && reason="explicit Deny${denysrc:+ in: $denysrc}"
    [[ "$pb" == "false" ]] && reason="blocked by PERMISSIONS BOUNDARY"
    [[ "$org" == "false" ]] && reason="blocked by an SCP (AWS Organizations)"
    [[ -n "$missingctx" ]] && reason="$reason; needs context: $missingctx"
    printf '%-28s %-52s %s\n' "$group" "$action" "MISSING - $reason"
  done < <(jq -r '.EvaluationResults[] | [
            .EvalActionName,
            .EvalDecision,
            (if .OrganizationsDecisionDetail.AllowedByOrganizations == null then "n/a" else (.OrganizationsDecisionDetail.AllowedByOrganizations | tostring) end),
            (if .PermissionsBoundaryDecisionDetail.AllowedByPermissionsBoundary == null then "n/a" else (.PermissionsBoundaryDecisionDetail.AllowedByPermissionsBoundary | tostring) end),
            ([.MatchedStatements[]? | select(.SourcePolicyType != null) | .SourcePolicyId] | unique | join(",")),
            ((.MissingContextValues // []) | join(","))
          ] | @tsv' <<<"$out")
done <<<"$checks"

echo
echo "Checked $total permissions: $((total-missing)) allowed, $missing missing."
[[ ${#failed_groups[@]} -gt 0 ]] && echo "Could not simulate: ${failed_groups[*]}"
echo "Note: 'Console bootstrap (approx.)' covers the one-time console steps and is indicative only."
echo "Note: the simulator ignores session policies and resource-based policies."
if [[ $missing -gt 0 || ${#failed_groups[@]} -gt 0 ]]; then exit 1; fi
exit 0
