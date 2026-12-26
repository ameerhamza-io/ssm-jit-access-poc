# Systems Manager Just-in-Time Access POC – Solution Design

| | |
|---|---|
| **Status** | Agreed design – implementation in progress |
| **Deployment** | Single AWS account, single Region (any Region that supports the SSM unified console and JIT), Terraform |
| **Date** | December 2026 |

---

## 1. Purpose

This POC shows that AWS Systems Manager can replace traditional jump hosts and privileged access management servers for server access:

- **Just-in-time (JIT) access**:
  - non-production is auto-approved;
  - production needs approval;
  - domain controllers are always denied.
- **Browser-based RDP** to Windows (Fleet Manager Remote Desktop) and **browser shell** to Linux (Session Manager), with **no inbound RDP or SSH ports**.
- **Session evidence**: Linux session logs and Windows RDP video recordings in an encrypted S3 bucket. CloudTrail records API activity.
- **Private-only connectivity**: servers sit in a private subnet. The SSM Agent only makes outbound HTTPS calls through VPC endpoints.

Everything is reproducible with Terraform, apart from a few one-time console steps (§6).

## 2. Target design vs. POC

| Target (multi-account) | POC (single account) |
|---|---|
| Entra ID (MFA) → IAM Identity Center → permission sets | Team signs in to its existing console role (SSO or identity broker), then **switches role** into purpose-built IAM roles. IAM permissions on those roles are the first gate. |
| Approver = Identity Center user or group | Approver = **named teammate**. The approver role trusts only that person's team-role session (`aws:userid` = `<role-id>:<session-name>`). No IAM users are created; an organization SCP blocks IAM user creation in the target account anyway. |
| Workload account: JIT, Fleet Manager, Session Manager | Same, in the demo account, using the **single-account unified console** setup |
| Network account: endpoints VPC + Transit Gateway | **Interface endpoints inside the workload VPC**; no Transit Gateway |
| Log Archive account: S3, KMS, organization CloudTrail | S3 + KMS in the demo account. **No new trail**: CloudTrail Event history (or an existing trail) shows the API calls. |

![Architecture](architecture.png)

The editable source is [`architecture.drawio`](architecture.drawio).

## 3. Access model

### 3.1 Decision flow

1. **IAM gate:** the role must hold the JIT requester permissions (`ssm:StartAccessRequest`, `ssm:GetAccessToken`, `ssm-guiconnect:*Connection`, …). Without them, AWS returns **AccessDenied** before JIT is involved.
2. **Node tags decide the outcome:**

| `Environment` | `DomainController` | Policy | Outcome |
|---|---|---|---|
| any | `true` | Deny-access | **Denied** |
| `nonprod` | `false` | Auto-approval | **Approved immediately, 1 hour** |
| `prod` | `false` | Manual approval | **Approver is emailed and approves or rejects.** Access lasts 2 hours once approved. |

No role tags are used; requesters are identified by IAM permissions only.

### 3.2 JIT policy types

JIT evaluates policies in a fixed order: **deny-access → auto-approval → manual approval**. If no policy applies to a node, nobody can request access to it.

**Deny-access policy (Cedar `forbid`)**
- Explicitly blocks access to matching nodes and always wins.
- AWS documents it as organization-wide, created from the delegated administrator.
- Whether it works in a standalone account is checked during bootstrap (runbook B2). The **fallback** is to leave the domain controller without an `Environment` tag, so that no policy matches it and it can't be requested.

**Auto-approval policy (Cedar `permit`)**
- **Exactly one per account and Region**; this is a design limit, not a quota that can be raised. The document name is fixed: `SSM-JustInTimeAccessAutoApprovalPolicy`.
- One policy can hold **many `permit` rules**.
- Access is fixed at **1 hour**.
- Our rule: `Environment == "nonprod"` and not `DomainController == "true"`.

**Manual-approval policy**
- Targets nodes by tag; up to 50 per account and Region.
- Up to **5 levels**, each with up to **5 approvers**. Levels run in order, and one approver per level is enough to pass that level.
- Approvers can be **IAM roles** or Identity Center users/groups. IAM users are not supported.
- Access duration is 1–336 hours.
- Our policy: `tag:Environment = prod`, **one level, one approver (`JIT-Demo-Approver`)**, 2 hours of access.

### 3.3 Roles and separation of duties

| Identity | Can be assumed by | Permissions | Demo purpose |
|---|---|---|---|
| `JIT-Demo-Requester` | Team console role (Switch role) | `ReadOnlyAccess` + JIT requester policy. **No `ssm:StartSession`.** | Requests and connects |
| `JIT-Demo-NoAccess` | Team console role (Switch role) | `ReadOnlyAccess` + explicit deny on JIT and session actions | Can use the account but cannot reach servers |
| `JIT-Demo-Approver` | **Only** the team-role sessions listed in `approver_session_names` | `ReadOnlyAccess` + JIT approver policy | Approves or rejects prod requests |

- **Requesters cannot approve their own requests.**
  - Only the listed approver sessions can assume the approver role.
  - With `enforce_separation_of_duties = true` (default), those same sessions are refused by the requester and no-access roles (`StringNotLike aws:userid`).
  - Setting it to `false` lets one person rehearse both personas; this is for rehearsals only.
- **Production rollout:** requester and approver become separate permission sets mapped to separate identity-provider groups, and nobody belongs to both groups.
- **Trust:** the demo roles trust only the team's console role, not each other. Console **Switch role** always switches from the original signed-in identity, so a full trust mesh isn't needed.
- **1-hour limit:** switching from one role to another limits sessions to 1 hour.

### 3.4 Notifications

Email only. Under Systems Manager → Settings → Just-in-time node access, each role is mapped to an email address (runbook B1).

## 4. Infrastructure

### 4.1 Network

- **VPC:** `10.60.0.0/16`, **one private subnet in one AZ** (demo). No internet gateway or NAT.
- **Endpoints:**
  - Interface endpoints `ssm`, `ssmmessages`, `kms`, with private DNS. Their security group allows 443 from the VPC only.
  - S3 gateway endpoint (log upload, agent updates).
  - **No `ec2messages` endpoint.** The SSM Agent uses `ssmmessages` from version 3.3.40.0, and Regions launched in 2024 or later only support `ssmmessages`.
- **Instance security group:** **no inbound rules**. Outbound allows 443 to the VPC CIDR and the S3 prefix list.

### 4.2 Servers

| Name | AMI | Type | Tags |
|---|---|---|---|
| `jit-demo-linux` | Amazon Linux 2023 | t3.micro | `Environment=nonprod`, `DomainController=false` |
| `jit-demo-windows-app` | Windows Server 2022 | t3.medium | `Environment=prod`, `DomainController=false` |
| `jit-demo-windows-dc` | Windows Server 2022 (Active Directory **not** installed; a tagged stand-in) | t3.medium | `Environment=prod`, `DomainController=true` |

All servers: IMDSv2 only, encrypted EBS, no public IP, no key pair.

**Windows login:**
- Terraform generates a random password and stores it as an SSM **SecureString** (encrypted with the demo KMS key).
- At first boot, user data reads it through the `ssm` endpoint and creates the local user `jitdemo`.
- The user is a member of **Remote Desktop Users**, not Administrators (configurable).

**Instance roles:**
- **Linux role:** `AmazonSSMManagedInstanceCore`, write session logs to the bucket, use the KMS key.
- **Windows role:** the same, plus read access to the password parameter.
- RDP recordings are uploaded by the Systems Manager service (`ssm-guiconnect`), not by the instance.

### 4.3 Logging and encryption

**KMS key (customer managed):**
- Rotation is enabled.
- Tagged `SystemsManagerJustInTimeNodeAccessManaged=true`, which JIT requires for session and recording keys.
- Used for the bucket, session encryption, RDP recording processing and the Windows password.

**S3 audit bucket:**
- SSE-KMS (bucket key), versioning, Block Public Access, TLS-only policy.
- The bucket policy allows `ssm-guiconnect.amazonaws.com` to upload recordings.
- **Lifecycle:** move to **Glacier Instant Retrieval at 90 days**, **delete at 365 days**. This is shown as configuration only in the demo.
- **Prefixes:** Linux session logs go to `session-logs/`. RDP recordings are written by the service; the recording API takes a bucket only, not a prefix.

**Session preferences** (`SSM-SessionManagerRunShell`, account and Region wide):
- S3 logging, with S3 encryption enforced.
- KMS session encryption.
- **15-minute idle timeout, 60-minute maximum session.** JIT does not end sessions on its own.

**CloudTrail:** no new trail. Event history (90 days) or an existing trail shows `StartAccessRequest`, `GetAccessToken`, `StartSession` and `SendAutomationSignal`.

## 5. Terraform implementation

```
bootstrap/state-backend/   S3 bucket for remote state (local state, run once)
terraform/
  modules/network          VPC, subnet, endpoints, SGs
  modules/logging          KMS key, audit bucket, lifecycle, policies
  modules/compute          instances, instance roles, Windows password parameter
  modules/iam              requester / no-access / approver roles (session-based separation of duties)
  modules/ssm-access       session preferences, JIT policies, RDP recording
  scripts/                 preflight checks, JIT document + RDP recording helpers (AWS CLI)
```

**What is automated:**

| Item | How |
|---|---|
| Network, compute, IAM, KMS, S3, session preferences | Native Terraform resources |
| JIT auto- and manual-approval policies | AWS CLI, run from Terraform (`terraform_data`), because of a provider bug: `aws_ssm_document` cannot read these document types ([#45569](https://github.com/hashicorp/terraform-provider-aws/issues/45569)) |
| RDP recording preferences | AWS CLI, run from Terraform (`ssm-guiconnect update/delete-connection-recording-preferences`) |
| State | S3 backend with native lock file (`use_lockfile`) |

## 6. One-time console steps (recorded for the demo video)

These are **account and Region level**: done once, and they stay on until turned off. Repeated `terraform apply`/`destroy` cycles don't need them again.

1. **Before Terraform:**
   - set up the Systems Manager unified console (single account);
   - enable JIT node access. This creates `SSM-JustInTimeAccessTokenRole`, and the 30-day free trial starts.
2. **After Terraform:**
   - email notification mapping for the approver role;
   - deny-access policy, or the fallback.

Details are in [bootstrap-runbook.md](bootstrap-runbook.md).

## 7. Demo scenarios

See [demo-script.md](demo-script.md). In summary:

1. **NoAccess role:** can see resources, but requesting access is refused (AccessDenied).
2. **Linux (non-prod):** auto-approved; browser shell; the session log appears in S3.
3. **Windows (prod):** request → approver email → approve → browser RDP; the recording appears in S3. A rejected request cannot connect.
4. **Domain controller:** denied.
5. **Evidence:**
   - KMS-encrypted objects;
   - the lifecycle rule;
   - CloudTrail events for request, token, session and approval.

## 8. Risks and open points

| Risk | Mitigation |
|---|---|
| Deny-access policy needs AWS Organizations | Confirmed: not available standalone; tag fallback used (runbook B2) |
| Exact manual-approval document format is not published by AWS | Format taken from a working provider bug report; if `create-document` rejects it, create the policy in the console and export it with `get-document` |
| Session preferences apply account and Region wide | Preflight warns if other managed nodes exist; `session_kms_encryption` can be switched off |
| Unified console setup creates account-level resources | Agreed with the account owner; runbook covers turning it off |
| Temporary credentials expire during long applies | Refresh and run `terraform apply` again (it carries on from where it stopped) |
| JIT charges after the free trial | Tear down and disable JIT after the demo |
| Per-app scoping with tag conditions | Tested: not supported on `ssm:StartAccessRequest`; see [findings](findings.md) |

## 9. References

- [Just-in-time node access](https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-just-in-time-node-access.html)
- [Setting up JIT](https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-just-in-time-node-access-setting-up.html)
- [Auto-approval policies](https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-just-in-time-node-access-create-auto-approval-policies.html)
- [Manual approval policies](https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-just-in-time-node-access-create-manual-policies.html)
- [Cedar statement structure](https://docs.aws.amazon.com/systems-manager/latest/userguide/auto-approval-deny-access-policy-statement-structure.html)
- [RDP recording](https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-just-in-time-node-access-rdp-recording.html)
- [Single-account unified console](https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-setting-up-single-account-region.html)
- [Fleet Manager Remote Desktop](https://docs.aws.amazon.com/systems-manager/latest/userguide/fleet-manager-remote-desktop-connections.html)
- [ec2messages vs ssmmessages](https://docs.aws.amazon.com/systems-manager/latest/userguide/systems-manager-setting-up-messageAPIs.html)
- [CreateDocument API](https://docs.aws.amazon.com/systems-manager/latest/APIReference/API_CreateDocument.html)
- [UpdateConnectionRecordingPreferences API](https://docs.aws.amazon.com/ssm-guiconnect/latest/APIReference/API_UpdateConnectionRecordingPreferences.html)
- [terraform-provider-aws#45569](https://github.com/hashicorp/terraform-provider-aws/issues/45569)
