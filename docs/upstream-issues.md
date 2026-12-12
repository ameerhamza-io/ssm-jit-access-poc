# Upstream issues and workarounds

Workarounds in this repo that exist only because of bugs or gaps elsewhere. Each entry is a candidate for an upstream contribution. Remove the workaround once the fix ships.

---

## 1. `aws_ssm_document` fails for JIT policy documents

| | |
|---|---|
| **Upstream** | [hashicorp/terraform-provider-aws#45569](https://github.com/hashicorp/terraform-provider-aws/issues/45569) – *aws_ssm_document resources for JITNA errors out on read/create* |
| **Status when checked (Dec 2026)** | Open. A community contributor proposed a fix in a comment; no merged PR was found. |
| **Affects** | `document_type = "AutoApprovalPolicy"` and `"ManualApprovalPolicy"` |
| **Seen with** | AWS provider v6.26.0 (as reported in the issue) |

### Symptoms

- **`terraform apply`:** the document **is created**, but the apply fails with:
  ```
  Error: reading SSM Document (...) permissions: operation error SSM: DescribeDocumentPermission,
  https response error StatusCode: 400, ... InvalidDocumentOperation:
  AutoApprovalPolicy documents can only be shared using RAM or resource policies.

  Error: Missing Resource Identity After Create
  ```
- **`terraform plan` / `destroy` afterwards:** the same `DescribeDocumentPermission` error. This blocks destroy.

### Root cause

`resourceDocumentFlatten` in `internal/service/ssm/document.go` always calls `DescribeDocumentPermission` after create and read, whatever the `document_type`. AWS rejects that call for the JIT document types. Create ends by calling read, so the error also shows up as "Missing Resource Identity After Create".

### Suggested fix (contribution outline)

1. In `resourceDocumentFlatten`, **skip `DescribeDocumentPermission`** when `document_type` is `AutoApprovalPolicy` or `ManualApprovalPolicy`, and leave `permissions` unset. The SDK already defines `DocumentTypeAutoApprovalPolicy` and `DocumentTypeManualApprovalPolicy`.
2. Make sure create and update never call `ModifyDocumentPermission` for those types, and reject a `permissions` block with a clear error.
3. Acceptance tests:
   - **Manual-approval document:** create, update and destroy. No account prerequisite.
   - **Auto-approval document:** the name must be `SSM-JustInTimeAccessAutoApprovalPolicy`, and JIT must be enabled in the test account.
4. Docs: add a note to `website/docs/r/ssm_document.html.markdown`:
   - the fixed name for the auto-approval policy;
   - only one auto-approval policy per account and Region;
   - `accessDuration` is in seconds.

### Workaround in this repo

[`terraform/modules/ssm-access/main.tf`](../terraform/modules/ssm-access/main.tf) uses `terraform_data` with `local-exec` provisioners that call [`terraform/scripts/jit-document.sh`](../terraform/scripts/jit-document.sh):

- **apply:** `create-document`, or `update-document` + `update-document-default-version` if the document already exists;
- **destroy:** `delete-document`;
- **content change:** detected through `triggers_replace = sha256(content)`.

### Migrating back once fixed

1. Bump the provider version to the release that contains the fix.
2. Replace each `terraform_data` with an `aws_ssm_document` (`document_format = "YAML"`, same `content`).
3. Run `terraform state rm` on the `terraform_data` resources, so their destroy step does not delete the live documents. Then `terraform import` the documents by name.
4. Run `terraform plan`; it should show no changes.

---

## 2. No Terraform resource for RDP recording preferences

| | |
|---|---|
| **API** | `ssm-guiconnect` `UpdateConnectionRecordingPreferences` / `GetConnectionRecordingPreferences` / `DeleteConnectionRecordingPreferences` |
| **Status when checked (Dec 2026)** | No resource found in the AWS provider. Possible new-resource contribution, e.g. `aws_ssmguiconnect_connection_recording_preferences`. |

### Workaround in this repo

`terraform_data` + [`terraform/scripts/rdp-recording.sh`](../terraform/scripts/rdp-recording.sh) calls `update-connection-recording-preferences` on apply and `delete-connection-recording-preferences` on destroy.

### Request shape (for a future resource)

```json
{
  "ConnectionRecordingPreferences": {
    "KMSKeyArn": "arn:aws:kms:<region>:<account>:key/<id>",
    "RecordingDestinations": {
      "S3Buckets": [{ "BucketName": "<bucket>", "BucketOwner": "<account>" }]
    }
  }
}
```

---

## 3. One-time console steps without a documented API

- The unified console (single account) and turning on JIT node access are documented as **console only**.
- The JIT setup IAM policy references Quick Setup (`ssm-quicksetup:*`, `AWS-QuickSetup-JITNA*` stacks), so an API path through Quick Setup probably exists.
- If one is confirmed, `aws_ssmquicksetup_configuration_manager` could automate this. Until then, see [bootstrap-runbook.md](bootstrap-runbook.md).
