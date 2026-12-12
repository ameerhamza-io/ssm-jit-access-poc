# Demo script (acceptance tests)

**Personas**

| Persona | How to become it |
|---|---|
| Engineer (requester) | Team role (SSO/broker) → **Switch role** → `JIT-Demo-Requester` |
| Engineer without JIT permissions | Team role (SSO/broker) → **Switch role** → `JIT-Demo-NoAccess` |
| Approver (a different person, listed in `approver_session_names`) | Team role (SSO/broker) → **Switch role** → `JIT-Demo-Approver` |

The switch-role links are printed by `terraform output switch_role_urls`. Use a **separate browser profile or private window** for the approver, so both personas can be on screen at the same time.

**Servers**

| Server | `Environment` | `DomainController` | Expected |
|---|---|---|---|
| `jit-demo-linux` | `nonprod` | `false` | Auto-approved (1 h) |
| `jit-demo-windows-app` | `prod` | `false` | Manual approval |
| `jit-demo-windows-dc` | `prod` | `true` | Denied |

---

## 0. Architecture walkthrough (1–2 min)

Show `docs/architecture.png`. Key points:

- No inbound ports, and no public IPs.
- The SSM Agent only makes outbound HTTPS calls through VPC endpoints.
- Logs and recordings are encrypted with a customer managed KMS key.

## 1. Network proof

1. EC2 → Instances: the three instances have **no public IP**.
2. Security group `jit-demo-instances`: **no inbound rules**.
3. VPC: no internet gateway and no NAT gateway. The route table only has local routes and the S3 gateway endpoint.

## 2. No JIT permissions = no access (`JIT-Demo-NoAccess`)

1. Switch to `JIT-Demo-NoAccess`. Show that it **can** browse EC2, S3 and the other services (it has read access to the account).
2. Systems Manager → **Explore nodes** → select `jit-demo-linux` → **Connect**.
3. ✅ Expected: **AccessDenied** on the access request.
4. Message: *being in the account is not the same as being able to reach a server.*

## 3. Non-prod: auto-approved Linux shell (`JIT-Demo-Requester`)

1. Switch to `JIT-Demo-Requester`.
2. Explore nodes → `jit-demo-linux` → **Connect** → enter a reason.
3. ✅ Expected: **approved immediately** (auto-approval policy), and a browser shell opens.
4. Run a few commands, e.g. `whoami`, `sudo cat /etc/os-release`, `ls /var/log`. Then **Terminate** the session.
5. Optional: show that the requester has **no standing access**. `aws ssm start-session --target <id>` with the requester's own credentials fails with AccessDenied.

## 4. Prod: manual approval for Windows RDP

1. As `JIT-Demo-Requester`: `jit-demo-windows-app` → **Connect** → enter a reason → **Submit request**.
2. ✅ Expected: the request status is **Pending**, and the approver receives an **email**.
3. Approver window (`JIT-Demo-Approver`): Systems Manager → **Just-in-time node access** → **Access requests** → open the request → **Approve**.
4. Requester window: **Connect** → **Remote Desktop**. Authentication type: **User credentials**:
   - user: `jitdemo`
   - password: from `terraform output -raw windows_password_command`, or ask the admin.
5. ✅ Expected: a Windows desktop **in the browser**. Open a few windows, e.g. Server Manager and Notepad. Then disconnect.
6. Optional: repeat with **Reject** to show that a rejected request cannot connect.

## 5. Domain controller: denied

1. As `JIT-Demo-Requester`: `jit-demo-windows-dc` → **Connect**.
2. ✅ Expected: the request is **denied** (deny-access policy). With the fallback tagging, it **cannot be requested** because no policy applies.

## 6. Evidence

1. S3 → `jit-demo-audit-…`:
   - `session-logs/`: the Linux session transcript (commands and output).
   - The RDP recording video: JIT → **Settings/Recordings** shows the status changing `Recording` → `Processing` → `Finished`.
2. Bucket **Properties**: default encryption = SSE-KMS with the demo key.
3. Bucket **Management**: the lifecycle rule moves objects to **Glacier Instant Retrieval at 90 days** and deletes them at **365 days**. Show the configuration only.
4. CloudTrail → **Event history**: filter by event name `StartAccessRequest`, `GetAccessToken`, `StartSession` and `SendAutomationSignal`. The events show who requested, who approved, and when.
5. Message: *CloudTrail records API activity; what happened inside the server is in the session logs and recordings.*
