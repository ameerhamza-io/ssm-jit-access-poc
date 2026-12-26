# SSM Just-in-Time Access POC

This POC uses Terraform to build server access with no inbound ports and just-in-time approval, using **AWS Systems Manager**:

- **Just-in-time (JIT) node access:**
  - non-prod servers are auto-approved;
  - prod servers need an approver (notified by email);
  - domain controllers are denied.
- **Windows:** Fleet Manager **Remote Desktop in the browser**, with **RDP session recording** to S3.
- **Linux:** **Session Manager** shell, with **session logging** to S3.
- **Network:** all servers are in a **private subnet**, with no inbound rules and no public IPs. The SSM Agent only makes outbound HTTPS (443) calls through VPC endpoints.
- **Encryption:** everything is encrypted with a **customer managed KMS key**. Logs and recordings move to Glacier Instant Retrieval after 90 days and are deleted after 365 days.

The whole demo runs in **one AWS account** and uses IAM roles in place of IAM Identity Center.

![Architecture](docs/architecture.png)

| Doc | What it covers |
|---|---|
| [docs/solution-design.md](docs/solution-design.md) | Design, decisions, research findings |
| [docs/bootstrap-runbook.md](docs/bootstrap-runbook.md) | One-time console steps (record them) |
| [docs/demo-script.md](docs/demo-script.md) | Step-by-step demo and acceptance tests |
| [docs/upstream-issues.md](docs/upstream-issues.md) | Provider bugs/gaps we work around (contribution candidates) |

---

## What gets deployed

| Module | Resources |
|---|---|
| `network` | VPC; one private subnet (one AZ); no IGW or NAT; interface endpoints `ssm`, `ssmmessages`, `kms`; S3 gateway endpoint; security groups (instances have **no inbound rules**) |
| `logging` | KMS key (tagged `SystemsManagerJustInTimeNodeAccessManaged=true`); audit S3 bucket (SSE-KMS, versioned, TLS only, lifecycle rule moving objects to Glacier IR at 90 days and deleting at 365 days); bucket policy for RDP recordings |
| `compute` | Amazon Linux 2023 (`Environment=nonprod`), Windows Server 2022 app (`Environment=prod`), Windows Server 2022 "DC" (`DomainController=true`); one instance role for Linux and one for Windows; local Windows demo user whose password is in Parameter Store (SecureString) |
| `iam` | `JIT-Demo-Requester`, `JIT-Demo-NoAccess`, `JIT-Demo-Approver` roles. The approver role can be assumed only by the named approver sessions of the team role, and those sessions cannot assume the requester role. No IAM users are created. |
| `ssm-access` | Session Manager preferences (S3 logging, KMS, timeouts); JIT auto-approval policy (Cedar); JIT manual-approval policy (prod); RDP recording preferences |

### How access is decided

```
Engineer signs in with the team role (SSO/broker) ──Switch role──► JIT-Demo-Requester
  1. IAM: does the role have JIT permissions?        no  ──► AccessDenied   (JIT-Demo-NoAccess)
  2. Server tag DomainController = true?             yes ──► Denied
  3. Server tag Environment = nonprod?               yes ──► Auto-approved for 1 hour
  4. Server tag Environment = prod?                  yes ──► Email to approver ──► approve / reject
     (approver = named teammate's team-role session ──► JIT-Demo-Approver role; requesters cannot approve)
```

---

## Prerequisites

| Item | Notes |
|---|---|
| Terraform | >= 1.10 (uses S3 native state locking) |
| AWS CLI v2 | Recent enough to include `ssm-guiconnect` commands. Terraform calls it for the JIT policies and RDP recording. |
| `bash`, `jq` | For the helper scripts (Linux, macOS or WSL) |
| Credentials | A role in the target account that can create VPC, EC2, IAM roles and users, KMS keys, S3 and SSM resources (SSO, an identity broker, `aws configure sso`, …). `scripts/check-permissions.sh` verifies this. |

---

## Step-by-step deployment

All commands are run from the repo root unless stated otherwise.

### 0. Get credentials

```bash
# Use whatever your organisation uses to get temporary credentials for a role in
# the target account (IAM Identity Center / aws sso login, an identity broker, ...).
export AWS_PROFILE=<profile-for-the-target-account>   # or export AWS_ACCESS_KEY_ID/... directly

aws sts get-caller-identity        # confirm account + role
export AWS_REGION=<region>
```

> Temporary credentials usually expire after about an hour. If an apply fails with `ExpiredToken`, refresh them and run the same command again; Terraform carries on from where it stopped.

### 1. Preflight checks (read-only)

```bash
./terraform/scripts/preflight.sh <account-id> <region> <team-role-arn>
```

This checks the credentials, the Region, existing Session Manager settings and other instances in the Region, and finally runs **`check-permissions.sh`**. That script uses the IAM policy simulator to test **every permission this stack needs** against the identity you are running as. It covers all of its inline and managed policies, its permissions boundary and any SCPs, and prints a table with `OK` or `MISSING - <reason>` for each action:

```bash
# Can also be run on its own (principal defaults to the current role):
./terraform/scripts/check-permissions.sh <account-id> <region> [project-name] [principal-arn]
```

Read the `[WARN]` and `MISSING` lines. The important ones:

- **The Region is not in the JIT Region list, or is a disabled opt-in Region.** Pick another Region. As of the AWS docs, JIT and the unified console are available in: `us-east-1`, `us-east-2`, `us-west-1`, `us-west-2`, `ca-central-1`, `sa-east-1`, `ap-south-1`, `ap-northeast-1`, `ap-northeast-2`, `ap-southeast-1`, `ap-southeast-2`, `eu-central-1`, `eu-north-1`, `eu-west-1`, `eu-west-2`, `eu-west-3`.
- **Missing permissions marked "blocked by PERMISSIONS BOUNDARY" or "SCP".** Adding identity policies won't fix these. If the boundary only allows creating roles that carry a specific boundary, set `permissions_boundary_arn`.

- **`SSM-SessionManagerRunShell` already exists.** Someone has already set Session Manager preferences in this account and Region. Either import it in step 5, or set `manage_session_preferences = false`.
- **There are other managed nodes in the Region.** Our session preferences (S3 logging plus KMS encryption) apply to every Session Manager session in the account and Region. If other teams use Session Manager there, set `session_kms_encryption = false`.

### 2. One-time console setup, part A (record it)

Follow **[docs/bootstrap-runbook.md – Part A](docs/bootstrap-runbook.md#part-a--before-the-first-terraform-apply)**:

1. Set up the Systems Manager unified console (single account).
2. Enable just-in-time node access.

### 3. Create the Terraform state bucket (once)

```bash
cd bootstrap/state-backend
cp terraform.tfvars.example terraform.tfvars      # set account_id
terraform init
terraform apply
terraform output -raw backend_hcl > ../../terraform/backend.hcl
cd ../..
```

This small configuration keeps its own state locally, in `bootstrap/state-backend/terraform.tfstate`. Keep that file; it is git-ignored.

### 4. Configure the demo stack

```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars`:

```hcl
account_id     = "<account-id>"
region         = "<region>"   # must support the SSM unified console + JIT
project_name   = "jit-demo"
entry_role_arn = "arn:aws:iam::<account-id>:role/<team-console-role>"
```

### 5. Deploy

```bash
terraform init -backend-config=backend.hcl

# Only if preflight said SSM-SessionManagerRunShell already exists:
# terraform import 'module.ssm_access.aws_ssm_document.session_preferences[0]' SSM-SessionManagerRunShell

terraform plan -out tfplan
terraform apply tfplan
```

This takes about 5–8 minutes. The Windows servers need roughly another 5 minutes after the apply to boot, register with Systems Manager and create the demo user.

Useful outputs:

```bash
terraform output instances
terraform output switch_role_urls
terraform output -raw windows_password_command   # prints the command; run it to get the password
```

### 6. One-time console setup, part B (record it)

Follow **[docs/bootstrap-runbook.md – Part B](docs/bootstrap-runbook.md#part-b--after-the-first-terraform-apply)**:

1. Map the demo roles to email addresses (Systems Manager → Settings → Just-in-time node access tab).
2. Create the deny-access policy for domain controllers, or (standalone account) apply the tag fallback.
3. Check the policies, recording settings and nodes in the console.

### 7. Check role switching

- **Requester** (any team member *not* listed in `approver_session_names`): sign in with the team role and open the `requester` and `noaccess` URLs from `terraform output switch_role_urls`.
- **Approver** (the teammate listed in `approver_session_names`): sign in with the team role and open the `approver` URL.
- **Separation of duties:** the approver's attempt to switch into `JIT-Demo-Requester` should fail. So should a requester's attempt to switch into `JIT-Demo-Approver`.

> Your session name is the last part of `aws sts get-caller-identity` → `assumed-role/<role>/<SESSION-NAME>`. If a switch fails unexpectedly, check that the console session uses the same session name as the CLI.

### 8. Check that the nodes are online

```bash
aws ssm describe-instance-information \
  --query 'InstanceInformationList[].[InstanceId,PingStatus,PlatformName,AgentVersion]' --output table
```

All three should show `Online`. Then run the **[demo script](docs/demo-script.md)**.

---

## Teardown

Before destroying, keep a private copy (outside the repo) of `terraform/terraform.tfvars`, `terraform/backend.hcl` and `bootstrap/state-backend/terraform.tfstate`, plus any logs or recordings you need from the audit bucket. Everything else is in git, so the stack can be rebuilt with the deployment steps above.

```bash
cd terraform
terraform init -backend-config=backend.hcl   # if this is a fresh clone
terraform plan -destroy -out destroy.tfplan  # review: only jit-demo resources
terraform apply destroy.tfplan
```

`terraform destroy` removes:

- the JIT approval policies and the RDP recording preferences (through the AWS CLI);
- the instances, the network, the audit bucket (including logs and recordings), the KMS key (scheduled for deletion after 7 days; cancel with `aws kms cancel-key-deletion` if needed), the Windows password parameter and the IAM roles.

Not removed by Terraform (console):

- email contacts in the JIT settings;
- the RDP recording setting is cleared by the destroy script; check it shows **Disabled**.

Optional extras:

- **State bucket:** empty all object versions first, then `cd bootstrap/state-backend && terraform destroy`.
- **Account-level features:** turn off JIT and the unified console in the console (see the runbook). JIT is charged per managed node-hour once the free trial ends, so turn it off unless the demo will be run again soon.

---

## Security and privacy practices

This repository is meant to be shareable, so it contains **no account IDs, names, emails or organisation details**:

- **Nothing account-specific is committed.** Account-specific inputs live only in git-ignored files (`terraform.tfvars`, `backend.hcl`). The committed `*.example` files use AWS documentation placeholders (`111122223333`).
- **Run `tools/check-sensitive.sh --install` once after cloning.** It installs a pre-commit hook that blocks:
  - real account IDs, email addresses and AWS keys;
  - any term you list in a git-ignored `.sensitive-terms` file (one term per line, e.g. organisation, customer or internal tool names).
- **Commit with a personal (or GitHub noreply) address, never a work email.** Set it for this repo only: `git config user.email "<personal-email>"`. The hook refuses an empty identity, or an email that contains a denylisted term such as a work domain.
- **Secrets are generated, never typed:**
  - Windows demo password: `random_password` → SSM SecureString (KMS).
  - It exists in the **Terraform state**, so the state bucket is private, versioned, encrypted and TLS-only. Never commit state files.
- **Least privilege:**
  - no standing `ssm:StartSession`;
  - the approver role can be assumed only by named approver sessions, and those sessions cannot request access;
  - no IAM users or long-term credentials are created;
  - instances have no inbound rules and no public IPs;
  - IMDSv2 is enforced.

## Notes and known limitations

- **Findings:** see [docs/findings.md](docs/findings.md) for test results, setup issues and fixes, the per-application scoping test, domain controller access options and cost.
- **Upstream issues:** see [docs/upstream-issues.md](docs/upstream-issues.md) for the provider bug and missing resources this repo works around, with contribution notes.

- **JIT policies are created with the AWS CLI, run from Terraform** (`terraform_data` + `scripts/jit-document.sh`). The AWS provider's `aws_ssm_document` cannot read `AutoApprovalPolicy` or `ManualApprovalPolicy` documents yet ([hashicorp/terraform-provider-aws#45569](https://github.com/hashicorp/terraform-provider-aws/issues/45569)), which breaks plan and destroy. The script creates or updates the documents on apply and deletes them on destroy.
- **The auto-approval policy name is fixed** (`SSM-JustInTimeAccessAutoApprovalPolicy`), and only one is allowed per account and Region. Put more rules in the same document as extra Cedar `permit` statements.
- **Manual-approval policy:**
  - Targets nodes by tag (`tag:Environment = prod`).
  - Access lasts `manual_approval_access_hours` (default 2).
  - One level with one approver (`JIT-Demo-Approver`). Up to 5 levels × 5 approvers are possible.
- **Deny-access policy:** needs AWS Organizations; not available in a standalone account (tested). See runbook B2 for the tag fallback.
- **JIT does not end sessions automatically.** Session preferences set a 15-minute idle timeout and a 60-minute maximum session duration.
- **Windows sign-in:** the demo uses a local Windows user (standard user, not an administrator), whose password is generated by Terraform and stored as a SecureString. Requesters may read only that parameter. Production should use personal domain accounts.
- **No `ec2messages` endpoint.** SSM Agent 3.3.40.0 and later uses `ssmmessages`, and current AMIs ship newer agents.
- **Switch Role has a 1-hour limit.** Switching from one role to another limits console sessions to 1 hour, which matches the 1-hour auto-approval window.
- **The audit bucket has `force_destroy = true`** so that the demo can be removed cleanly. Remove that setting for anything beyond a demo.
