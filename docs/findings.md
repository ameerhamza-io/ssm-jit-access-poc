# Findings and lessons learned

Results from building, dry-running and recording the demo. Read this before rebuilding or taking the design to production.

## Test results

| # | Scenario | Result |
|---|---|---|
| 1 | No-access role tries to connect | Denied (no JIT permissions) |
| 2 | Requester → Linux (`Environment=nonprod`) | Auto-approved; shell in browser; session log in S3 (KMS-encrypted) |
| 3 | Requester → Windows app (`Environment=prod`) | Pending → approver email → approved → Fleet Manager RDP; recording (MP4) in S3 |
| 4 | Approver revokes an approved request | Requester can no longer connect |
| 5 | Approver rejects a request | Request closed, requester notified |
| 6 | Requester → domain controller | Rejected immediately: "no approval policies apply to this node" |
| 7 | Requester tries to read or delete audit logs | Can list, cannot download or delete |
| 8 | Standard Windows user tries an admin action | UAC asks for admin credentials (no admin rights) |

## Setup issues and fixes

- **Unified console setup failed in "Diagnose and remediate".** The account already had an `AWS-QuickSetup-SSM-LocalExecutionRole` with no policies. Fix: attach the AWS managed policies `AWSQuickSetupSSMDeploymentRolePolicy` and `AWSQuickSetupSSMDeploymentS3BucketRolePolicy` to that role, then retry. (Runbook A1.)
- **Email notifications are not on the JIT page.** They are under Systems Manager → **Settings** → **Just-in-time node access** tab → **Email notifications** → **Contacts**. Map every demo role (requester, no-access, approver) to an email address; requesters get status emails too. (Runbook B1.)
- **Email is sent by Systems Manager itself** (service-linked role `AWSServiceRoleForSystemsManagerNotifications`), not by SNS or SES.
- **Deny-access policy is not available in a standalone account** (it needs AWS Organizations). The tag fallback was used: the DC has no `Environment` tag, so no policy matches it. (Runbook B2.)
- **Requesters could not read the Windows password** (`kms:Decrypt` denied). The requester policy now allows reading only that parameter, and decrypting only through Parameter Store for that parameter. Reading it grants nothing on its own; RDP still needs JIT approval.
- **Approver identity without IAM users.** Organization SCPs can block `iam:CreateUser`. The approver role trusts the team role only for named session names (`approver_session_names`).
- **Single-person testing.** Set `enforce_separation_of_duties = false` and list your own session name as an approver, so one person can request and approve. Set it back to `true` for anything shown as "the real thing".

## Per-application scoping (tested, does not work with tags)

Goal: App A engineers can request only App A servers.

- Tried: one requester role per team (`Team` tag) and an IAM condition on `ssm:StartAccessRequest` comparing the server's `App` tag with the role's `Team` tag, using both `ssm:resourceTag/App` and `aws:ResourceTag/App`.
- Result: **every request was denied**, including the ones that should match. `ssm:StartAccessRequest` does not evaluate resource-tag conditions (December 2026).
- Change reverted. Working alternatives:
  1. **Separate accounts per application.** Cleanest; it also hides other apps' servers, which IAM cannot do inside one account (`ec2:DescribeInstances` and `ssm:DescribeInstanceInformation` cannot be tag-scoped).
  2. **Explicit server ARNs per team** in the requester policy, generated from tags by Terraform. Works, but is static.
  3. **Per-app approvers** (manual approval policies per `App` tag), plus an organization deny policy comparing the caller's team with the server's tag.

## Behaviour worth knowing

- **Session logging is a Session Manager setting, not a JIT feature.** All shell sessions in the account and Region are logged, with or without JIT. JIT adds *who/when* control: no standing access, approval by tag, time-bound access, revoke, and the request/approval trail.
- **RDP recording needs JIT.** It is only available in accounts and Regions where JIT is enabled.
- **Broader roles bypass JIT.** Any role with `ssm:StartSession` can still connect directly. In production, everyday permission sets must not have it.
- **Approver cannot connect.** The approver role can view, approve, reject and revoke, but has no `ssm:StartSession` or `ssm:StartAccessRequest`.
- **Page reload during a shell session** ends that session and starts a new one with a new session ID; the shell state is lost. Both sessions are logged (the first log is uploaded when that session ends, at the latest after the idle timeout). No new JIT request is needed inside the approved window.
- **No internet from the servers.** No internet gateway or NAT; only VPC endpoints (`ssm`, `ssmmessages`, `kms`, S3 gateway). Amazon Linux 2023 repositories are in S3 and should work through the S3 gateway endpoint; Windows Update, pip, npm and similar need a NAT gateway or central egress.
- **No RDP playback in the console.** Download the MP4 from S3. Recordings appear 5–15 minutes after the session ends.
- **Linux `ssm-user` has passwordless sudo.** For production, enable Run As with per-user OS accounts.
- **Logs are deletable by account admins.** Production: Log Archive account + S3 Object Lock.

## Domain controller access in production

"Never" means "never through the normal path":

1. **Planned work:** a dedicated manual-approval policy targeting only DCs (e.g. `Tier=0`), requestable by a small Tier-0 group, two approval levels (security + AD owner), short window, change ticket in the reason. Do not cover DCs with the deny policy (deny is evaluated first and cannot be approved). Keep DCs out of the normal prod policy so only one manual policy matches.
2. **Emergencies:** a break-glass role allowed `ssm:StartSession` only on DC-tagged servers, MFA, EventBridge alert on use, quarterly test.
3. **Reduce the need:** remote AD admin tools from hardened admin workstations; patching through Patch Manager.

## Cost (December 2026, verify before quoting)

| Item | Price |
|---|---|
| JIT node access | $0.0137 per node-hour (first tier), about $10 per node per month; applies to all SSM-managed nodes in the account/Region once enabled |
| JIT free trial | Pricing page: rest of the enabling billing cycle plus one more; FAQ: 30 days |
| Session Manager, Fleet Manager (EC2) | No additional charge |
| Interface VPC endpoint | About $0.01 per endpoint per AZ per hour, plus data |
| KMS customer managed key | $1 per month plus requests |

Sources: [Systems Manager pricing](https://aws.amazon.com/systems-manager/pricing/), [JIT FAQ](https://docs.aws.amazon.com/systems-manager/latest/userguide/just-in-time-node-access-faq.html), [PrivateLink pricing](https://aws.amazon.com/privatelink/pricing/).
