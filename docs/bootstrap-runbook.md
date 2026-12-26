# Bootstrap runbook (one-time console steps, record these)

Some settings can only be turned on from the AWS console. They are **account + Region level** and stay on until someone turns them off. `terraform destroy` / `apply` cycles do **not** require repeating them.

Do them while screen-recording, so the clip can be used in the demo video as "one-time setup".

> Region for everything below: the Region set in `terraform.tfvars` (shown as `<region>`).
> Signed in as: your normal team role (SSO or identity broker).

---

## Part A – before the first `terraform apply`

### A1. Set up the Systems Manager unified console (single account)

1. Open **Systems Manager** in `<region>`.
2. Choose **Get started / Enable Systems Manager** and pick the **single account and Region** option. You don't need AWS Organizations or a delegated administrator.
3. Review the options:
   - **Default Host Management Configuration (DHMC):** optional. Our instances have their own instance profiles either way.
   - **Inventory collection** and **SSM Agent auto-update:** optional; keep the defaults or turn them off for the demo.
4. **Submit**, then wait until the status is complete (a few minutes).

> **If the setup fails** (check **Diagnose and remediate** / Quick Setup): an existing `AWS-QuickSetup-SSM-LocalExecutionRole` may have no policies. Attach the AWS managed policies `AWSQuickSetupSSMDeploymentRolePolicy` and `AWSQuickSetupSSMDeploymentS3BucketRolePolicy` to it and retry.

What this creates in the account/Region (talk through it on the video):

- IAM roles: `RoleForAutomation`, `RoleForLifecycleManagement`, the diagnosis roles, and others.
- State Manager associations (DHMC, agent updates, inventory, Explorer).
- A diagnosis S3 bucket and two Lambda functions.

### A2. Enable just-in-time node access

1. Systems Manager → **Just-in-time node access** → **Enable just-in-time node access**.
2. Confirm. This creates the service role `SSM-JustInTimeAccessTokenRole`, which our approval policies reference.
3. Mention on the video: the **30-day free trial** starts now; after that JIT is charged per Systems Manager pricing.

Check from a terminal:

```bash
aws iam get-role --role-name SSM-JustInTimeAccessTokenRole --query Role.Arn
```

---

## Part B – after the first `terraform apply`

### B1. Email notifications

The email settings are **not** on the Just-in-time node access page:

1. Systems Manager → **Settings** (left menu) → **Just-in-time node access** tab → **Email notifications**.
2. **Email preferences:** enable "Notify requester…" and "Notify approvers…".
3. **Contacts → Add user email:** map each role to an address:
   - `JIT-Demo-Approver` → approver's email (approval requests);
   - `JIT-Demo-Requester` and `JIT-Demo-NoAccess` → requester's email (status updates).
4. Save. Emails are sent by Systems Manager (service-linked role), not SNS/SES.

### B2. Deny-access policy for domain controllers

AWS documents the deny-access policy as organization-wide. Check whether the console offers it in this single account:

1. Systems Manager → **Just-in-time node access** → **Manage node access / Policies** → **Deny-access policy** → **Create**.
2. Paste:

   ```cedar
   forbid (
       principal,
       action == AWS::SSM::Action::"getTokenForInstanceAccess",
       resource
   )
   when {
       resource.hasTag("DomainController") &&
       resource.getTag("DomainController") == "true"
   };
   ```

3. Save.
4. Export what was created, so it can be added to Terraform later:

   ```bash
   aws ssm list-documents --filters Key=DocumentType,Values=AutoApprovalPolicy --region <region>
   aws ssm get-document --name SSM-JustInTimeAccessDenyAccessOrgPolicy --region <region> --document-format YAML
   ```

**Tested result:** a standalone account does **not** offer the deny-access policy (it needs AWS Organizations). Use the fallback:

1. In `terraform/terraform.tfvars`, give the domain controller **no `Environment` tag**:

   ```hcl
   node_tags = {
     linux      = { Environment = "nonprod", DomainController = "false" }
     windows    = { Environment = "prod",    DomainController = "false" }
     windows_dc = { DomainController = "true" }
   }
   ```

2. Run `terraform apply`. No approval policy now matches the DC, so **nobody can even request access** to it. The auto-approval policy already excludes `DomainController=true`.

### B3. Look at what Terraform configured (good footage for the video)

- **Just-in-time node access → Policies:** `SSM-JustInTimeAccessAutoApprovalPolicy` (Cedar) and `JIT-Demo-ProdManualApproval`.
- **Just-in-time node access → Settings → RDP recording:** bucket `jit-demo-audit-…` and the KMS key.
- **Session Manager → Preferences:** S3 logging, KMS encryption and timeouts.
- **Fleet Manager:** three managed nodes online (Linux, Windows app, Windows DC).

---

## Turning it off (only if you want to remove everything)

1. `terraform destroy` (see README).
2. Systems Manager → **Just-in-time node access** → **Settings** → **Disable**.
3. Systems Manager → **Settings** → disable the unified console (removes the Quick Setup resources).
