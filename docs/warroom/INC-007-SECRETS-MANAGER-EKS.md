# INC-007: AWS Secrets Manager and EKS runtime secrets (design and approval request)

| | |
|---|---|
| Branch | `warroom/inc-007-secrets-manager-eks-integration` |
| Base | `warroom/inc-007-green-pipeline` @ `896e7912c9a8a6c0d7c737b912bc70d84b551f72` (fetched and matched `origin` on 2026-12-02) |
| Status | **Closed 2026-12-03.** Deployed and validated on 2026-12-02/03 (§10–11), then the application infrastructure was torn down under the owner-approved Phase A (§12). The CloudTrail chain, the state backend and the admin path remain. §1–9 are the original design record. |

## 1. Architecture

```
Secrets Manager  posture/dev/database ─┐  (KMS CMK alias/posture/dev/secrets)
                 posture/dev/ghcr     ─┤
                                       │ GetSecretValue (+ kms:Decrypt via secretsmanager only)
IAM role posturesec-eks-eso-reader  <──┘  IRSA: trusts ONLY system:serviceaccount:posturesec:posturesec-secrets-reader
        ▲ AssumeRoleWithWebIdentity (token ESO requests for that SA)
External Secrets Operator 2.15.0 (controller: no AWS permissions)
        │ SecretStore aws-secrets-manager (namespace posturesec)
        ├─ ExternalSecret posturesec-db-secret ─> Secret posturesec-db-secret ─> files: db POSTGRES_*_FILE, backend /app/.env (since 2026-12-08)
        └─ ExternalSecret ghcr-secret          ─> Secret ghcr-secret (dockerconfigjson) ─> imagePullSecrets
```

- **Values never enter Git or Terraform.** Terraform creates the secret containers, KMS key and role, and outputs ARNs only. It has no `aws_secretsmanager_secret_version`, so plan and state hold no plaintext. Values are written out-of-band (§5).
- **Runtime, not hardcoded.** The backend and db already read `posturesec-db-secret` / `ghcr-secret` by name, so `k8s/posturesec.yaml` workloads are **unchanged**. ESO now produces those Secrets in place of `kubectl create secret`.
- **Publish and pull credentials are separate.** CI publishes with its own `GITHUB_TOKEN` (`packages: write`, `build-push` job only), which never reaches AWS or the cluster. The cluster pulls with a dedicated `read:packages`-only credential in `posture/dev/ghcr`. *(Design intent. As deployed on 2026-12-03 the stored token has `repo, write:packages`: §11.4 finding 7, runbook §5.5.)*
- **`posture/dev/docker-registry` is not created.** Nothing needs it: app images are on GHCR, and postgres and busybox come from `public.ecr.aws` without auth. `k8s/dockerhub-secret.yaml.example` is referenced by no workload.
- **Why IRSA and not Pod Identity.** The cluster already has an OIDC provider and an approved IRSA role (EBS CSI, `main.tf`). Pod Identity would need a new `eks-pod-identity-agent` add-on (a change to the existing cluster plus a DaemonSet on every node). IRSA reuses what is deployed. The trust is scoped to one ServiceAccount in one namespace. The ESO controller itself gets no role, so a SecretStore in another namespace cannot borrow it.

## 2. Changes on this branch

| File | Change |
|---|---|
| `terraform/secrets.tf` (new) | KMS CMK (rotation on, 30-day deletion window), key policy scoped to the key ARN, alias. 2 secret containers `posture/dev/{database,ghcr}` (CMK, 7-day recovery). IRSA role `posturesec-eks-eso-reader` + inline policy: `GetSecretValue`/`DescribeSecret` on those 2 ARNs only; `kms:Decrypt` on that key only with `kms:ViaService = secretsmanager.us-east-1.amazonaws.com` |
| `terraform/outputs.tf` | ARNs only: `runtime_secret_arns`, `eso_reader_role_arn`, `secrets_kms_key_arn` |
| `k8s/external-secrets.yaml` (new) | `posturesec-secrets-reader` SA (IRSA annotation, no token automount), namespaced `SecretStore`, two `ExternalSecret`s with explicit keys (nothing else in the remote secret reaches pods), `deletionPolicy: Retain`, sync-wave `-1` |
| `argocd/application-external-secrets.yaml` (new) | ESO Helm chart pinned `2.15.0`, CRDs, server-side apply |
| `docker-compose.yml`, `.env.example` (new) | The leaked Postgres password was **still hardcoded** in compose (db and backend). It now reads `${POSTGRES_PASSWORD:?…}` from the gitignored `.env`, and `docker compose` refuses to start without it |
| `README.md`, `backend/.env.example`, `deploy/setup.sh` | Also contained the leaked Postgres password (found by a no-print comparison against the value in `01b103f`). Now a placeholder, an empty value, and a required `DB_PASSWORD` env var respectively. This corrects `INC-007-REMEDIATION.md`, which said the leak was gone from the tree. **Still present by design (teaching evidence, owner decision):** `docs/sprint-7-validation/04-DSO-705-EVIDENCE.md`, `05-DSO-705-INSTRUCTOR-GUIDE.md`, `SPRINT-7-INSTRUCTOR-HANDOFF.md`, `SPRINT-7-SLIDES.md` (plaintext or base64). They are harmless only once the password is rotated |
| `tests/secrets/kind_eso_smoke.sh` (new) | Local end-to-end proof (§6) |

## 3. Expected Terraform plan (static, from the config; **not** a real plan)

Running `terraform plan` needs valid credentials for account `637551066935` (§7). Read from the configuration, the new resources are:

| Action | Address |
|---|---|
| + create | `aws_kms_key.secrets` |
| + create | `aws_kms_key_policy.secrets` |
| + create | `aws_kms_alias.secrets` (`alias/posture/dev/secrets`) |
| + create | `aws_secretsmanager_secret.runtime["database"]` (`posture/dev/database`) |
| + create | `aws_secretsmanager_secret.runtime["ghcr"]` (`posture/dev/ghcr`) |
| + create | `aws_iam_role.eso_reader` (`posturesec-eks-eso-reader`) |
| + create | `aws_iam_role_policy.eso_reader` |
| read | `data.aws_caller_identity.current` |

Expected: **7 to add, 0 to change, 0 to destroy.** That holds only if the remote state (`s3://posturesec-tfstate-637551066935/eks/terraform.tfstate`) matches the code. Two things must be confirmed by the real plan:
- INC-007 changed the module sources from the registry to git at the **same** versions, so `terraform init -upgrade` is needed and no resource change is expected.
- INC-007 added an AZ filter. It selects the same `a/b/c` zones, so no change is expected.

**Any `~` or `-` on the VPC, EKS or node group in the real plan means stop and review.**

## 4. Cost estimate (us-east-1 list prices; confirm in the AWS Pricing Calculator)

| Item | Monthly |
|---|---|
| Secrets Manager: 2 secrets × $0.40 | $0.80 |
| Secrets Manager API: ESO refresh 1h, about 5 `GetSecretValue`/h, about 3.6k calls × $0.05/10k | < $0.02 |
| KMS CMK | $1.00 (+$1 for each of the first two yearly rotations, so at most $3.00) |
| KMS requests: about 3.6k Decrypt × $0.03/10k | < $0.01 |
| IAM role/policy | $0 |
| ESO pods (3 small Deployments) on the existing 2× t3.medium nodes | $0 new (watch node headroom) |
| **Total** | **≈ $1.85/month** (year 1), at most ≈ $3.85 later |

Not included: VPC interface endpoints for Secrets Manager and STS (≈ $7.30/endpoint/AZ/month). Traffic uses the existing NAT gateway, which is acceptable for dev.

## 5. Secret creation and cut-over plan (owner, after approval)

0. **Revoke the previously exposed GitHub token first.** Use only a **new** classic PAT with `read:packages` only, owned by a bot account if possible. Do not reuse the leaked token or the leaked Postgres password.
1. `terraform plan -out tfplan` → review against §3 → `terraform apply tfplan`.
2. Write the values without echoing them and without putting them in argv or history (bash):
   ```bash
   read -rsp 'DB password: ' PW; echo; export PW
   jq -n '{POSTGRES_USER:"posturesec_user",POSTGRES_PASSWORD:env.PW,POSTGRES_DB:"posturesec_db"}' |
     aws secretsmanager put-secret-value --secret-id posture/dev/database --secret-string file:///dev/stdin
   unset PW
   read -rsp 'GHCR read:packages token: ' TK; echo; export TK
   jq -n '{username:"<bot-github-user>",token:env.TK}' |
     aws secretsmanager put-secret-value --secret-id posture/dev/ghcr --secret-string file:///dev/stdin
   unset TK
   ```
   The writer needs `secretsmanager:PutSecretValue` on the two ARNs and `kms:GenerateDataKey` on the key.
3. **Postgres keeps its old password** (it only reads `POSTGRES_PASSWORD` at `initdb`). Run `ALTER USER posturesec_user WITH PASSWORD …` per `docs/sprint-7-validation/DSO-705-SECRET-ROTATION.md` at the same time as step 2.
4. `kubectl apply -f argocd/application-external-secrets.yaml` and wait until ESO is healthy.
5. Merge to the tracked branch so Argo CD syncs `k8s/external-secrets.yaml`. ESO takes over `posturesec-db-secret` and `ghcr-secret` (verify with `kubectl get externalsecret -n posturesec`: `Ready=True`). Then `kubectl rollout restart deploy/posturesec-backend -n posturesec`, because env is read only at start.

## 6. Local verification (this tree)

| Check | Result |
|---|---|
| `terraform validate` | PASS |
| Checkov 3.3.29 Terraform gate (CI flags) | **FAIL ×2: `CKV2_AWS_57` (no automatic rotation) on both secrets.** True finding, **not suppressed**. AWS cannot rotate a GHCR PAT, and a rotation Lambda cannot reach in-cluster Postgres. Owner decision, §7 item 4. All other 69 checks pass (KMS rotation, CMK encryption, key policy, no wildcard IAM) |
| `docker compose config` without `.env` | refuses (fail-closed) |
| `tests/secrets/kind_eso_smoke.sh` (kind v1.37 node, ESO 2.15.0) | **ALL PASS**, exit 0: (a) the committed `k8s/external-secrets.yaml` (AWS SecretStore included) is accepted by server-side dry-run against the ESO CRDs; (b) `posturesec-db-secret` has exactly the 3 keys (an extra remote key did not leak) and the value matches; (c) `ghcr-secret` is a valid `dockerconfigjson` (username, password, base64 `auth`); (d) the committed db and backend Deployments roll out, the backend connects with the ESO-provided credentials, `/api/posts` returns 200 and it created 4/4 tables; (e) fail-closed: a missing remote key produces no Secret. Fake provider in place of AWS; values random per run, never printed |
| gitleaks 8.30.1 on every changed path | no leaks |
| Leaked Postgres value in the working tree | removed from the 3 working files; 4 evidence docs remain (§2) |

**GitHub run `46931441109` on `bb654c9` (branch push):**
- **Success:** lint ×2, test, dockerfile-lint ×2, sca ×2, image-scan ×2, pipeline-policy.
- **IaC Security Scan failure:** 69 passed / 2 failed, the same two `CKV2_AWS_57` findings as locally.
- **Secret Scan failure:** 116 commits scanned, the same 4 historical leaks as INC-007.
- **Delivery blocked:** `Security gates passed` failed, and `Build & Push` and the CI bot were **skipped**, so nothing was published.

Local runs prove the wiring. They do **not** prove the AWS path (IRSA, KMS, Secrets Manager); that needs the approved apply.

## 7. Approvals and blockers

1. **AWS credentials (BLOCKER).** Profile `postureblog-lab` returns `InvalidClientTokenId`; its static keys are revoked or invalid. Nothing in AWS could be inspected and no real plan generated. A valid credential for `637551066935` is needed (preferably SSO or an assumed role, not static keys).
2. **Account mismatch to resolve.** Terraform is guarded to `637551066935`, but local kubeconfig contexts for `posturesec-eks` point to accounts `955685857950` and `219366469043`. Which account runs the live cluster must be confirmed before any apply. If the cluster is not in `637551066935`, this Terraform does not manage it.
3. **Approve the apply:** the 7 resources in §3 and ≈ $1.85/month.
4. **Decide on `CKV2_AWS_57`.** Either accept a reviewed, per-resource exception (manual rotation via the DSO-705 runbook), or fund a rotation design (e.g. RDS with managed rotation). Until then the IaC gate on this branch is red, which is intended.
5. **Approve installing ESO** on the cluster (`argocd/application-external-secrets.yaml`).
6. Inherited from INC-007: secret-scan history decision, `dev` ruleset bypass for the bot, required check `Security gates passed`.

### IAM permissions the Terraform principal needs (in addition to its current EKS/VPC rights)
`kms:CreateKey, DescribeKey, EnableKeyRotation, GetKeyRotationStatus, PutKeyPolicy, GetKeyPolicy, CreateAlias, DeleteAlias, ListAliases, TagResource, ListResourceTags, ScheduleKeyDeletion`;
`secretsmanager:CreateSecret, DescribeSecret, GetResourcePolicy, TagResource, DeleteSecret` (on `posture/dev/*`);
`iam:CreateRole, GetRole, TagRole, DeleteRole, PutRolePolicy, GetRolePolicy, DeleteRolePolicy, ListRolePolicies, ListAttachedRolePolicies, ListInstanceProfilesForRole` (on `role/posturesec-eks-eso-reader`);
plus existing S3/DynamoDB state access. It needs **no** `secretsmanager:GetSecretValue`: Terraform never reads values.

## 8. Live environment reconciliation (2026-12-02, read-only)

**Finding: no PostureSec EKS cluster is deployed in any account reachable from this host.** The ESO, IRSA and Secrets Manager checks against a live cluster cannot run until one exists.

| Account | Local profile | Result |
|---|---|---|
| `637551066935` (Terraform target on this branch) | `postureblog-lab` | `InvalidClientTokenId`. The account has been unreachable since 2026-11-22 (`sprint7-hands-on/00-REPOINT-CHECKLIST.md`) |
| `955685857950` (re-pointed lab account; `provider.tf` on `demo/dso-704` and `feature/sprint-7-hands-on`) | `posturesec-deployer` (the **account root user**) | Valid. `eks list-clusters` is empty in **every** region. CloudTrail: `CreateCluster` 2026-12-01 19:26 → `DeleteNodegroup` 21:30 → `DeleteCluster` 21:39 (UTC+1). State `s3://posturesec-tfstate-955685857950/eks/terraform.tfstate` went from 64 resources to **0** (serial 44, 2026-12-01 20:42 UTC). No NAT, EIP, non-default VPC, EC2, OIDC provider, Secrets Manager secret or EKS log group left. 4 customer KMS keys are `PendingDeletion`. Remaining: role `posturesec-tf-deployer-lab` (never used). vCPU quota is now 16 (on-demand) / 32 (spot), so the earlier quota blocker is gone |
| `219366469043` | none (kubeconfig user falls back to the default chain, which is invalid) | API endpoint resolves but times out. No credentials for this account exist locally; its status is unknown. The repoint checklist marks the context for deletion |
| `kind-posturesec` | n/a | Local kind cluster, not EKS |

Kubeconfig: not updated, because there is no cluster to target. The `955685857950` context is stale (endpoint NXDOMAIN).

### Repository vs live
- This branch (from INC-007, which derives from `dev`) still targets the dead account: `terraform/provider.tf` (`allowed_account_ids`, state bucket) and the IRSA role ARN in `k8s/external-secrets.yaml`. The re-point to `955685857950` exists only on `demo/dso-704` / `feature/sprint-7-hands-on`, not on `dev`.
- **Proposed change (not made):** cherry-pick the `provider.tf` re-point to `955685857950`, and change the role ARN in `k8s/external-secrets.yaml` to `arn:aws:iam::955685857950:role/posturesec-eks-eso-reader`. That account is still to be confirmed as the intended long-term target.

### Security finding (account `955685857950`)
- **Root access keys are present and root MFA is disabled** (`AccountAccessKeysPresent=1`, `AccountMFAEnabled=0`). Every call above ran as root.
- Recommended, owner action:
  1. Enable root MFA.
  2. Use `posturesec-tf-deployer-lab` (its trust has no MFA condition; add one) through an `assume_role` profile, or IAM Identity Center.
  3. Then deactivate and delete the root access key.

### Real-AWS validation still outstanding (after the cluster exists and the apply is approved)
1. `terraform plan` on the re-pointed config shows the 7 secret, KMS and IAM additions alongside the cluster stack.
2. `aws iam get-role posturesec-eks-eso-reader`: the trust `sub` is `system:serviceaccount:posturesec:posturesec-secrets-reader` and `aud` is `sts.amazonaws.com`, with the cluster's OIDC provider ARN.
3. `aws iam simulate-principal-policy` for that role: `GetSecretValue` is allowed on the 2 ARNs and denied on any other secret. `kms:Decrypt` is allowed only with `ViaService`.
4. ESO installed and healthy (`kubectl get pods -n external-secrets`, CRDs `external-secrets.io/v1`).
5. `kubectl get secretstore -n posturesec aws-secrets-manager`: `Ready=True` (this proves IRSA → STS → Secrets Manager).
6. Existing Secrets: `kubectl get secret posturesec-db-secret ghcr-secret -n posturesec -o jsonpath='{.metadata.ownerReferences}'`. If unowned, decide whether ESO adopts them or the operator deletes them at cut-over. Do not test this by overwriting.
7. `ExternalSecret`s `Ready=True`, `ghcr-secret` pulls from GHCR, backend rollout healthy, `/api/posts` 200.

## 9. Account migration to 955685857950 (owner decision 2026-12-02)

Permanent account `955685857950`, region `us-east-1`. The deployment identity is `posturesec-tf-deployer-lab`, assumed with MFA. Root is never used for Terraform.

### 9.1 Identity changes applied (IAM only, no cost); policies in `deploy/iam/`
| Change | Why | Verified (IAM policy simulator / Access Analyzer) |
|---|---|---|
| Group `posturesec-admins`: `AdministratorAccess` + inline `require-mfa` (deny everything without MFA except MFA self-enrolment) | Admin path that replaces root access keys | `ec2:DescribeVpcs` without MFA → explicitDeny |
| User `posturesec-admin` in that group: **no password, no access key** (the owner creates them, §9.2) | The user is created; credentials stay with the owner | — |
| Role trust: account principal, limited to `aws:PrincipalArn = user/posturesec-admin`, `aws:MultiFactorAuthPresent = true`, `aws:MultiFactorAuthAge < 3600` | The old trust allowed any principal in the account (and root cannot assume roles: verified, `Roles may not be assumed by root accounts`) | AssumeRole without MFA → explicitDeny; with MFA → allowed |
| Role policy + `IAMScopedToProjectPolicies` (`iam:*Policy*` on `policy/posturesec*`) | The EKS module creates its cluster-encryption policy; the old policy would have failed at apply | `CreatePolicy policy/posturesec-eks-…` allowed; `policy/other` denied |
| Role policy + `SecretsManagerProjectSecretContainers` (create/describe/delete/tag on `secret:posture/dev/*`, **no `GetSecretValue`/`PutSecretValue`**) | `terraform/secrets.tf` | allowed on `posture/dev/*`; `prod/*` denied; `GetSecretValue` denied |
| Role policy + `DenySelfModification` | `role/posturesec*` matched the deployer role itself, so it could rewrite its own policy | `PutRolePolicy`/`UpdateAssumeRolePolicy` on itself → explicitDeny |
| Access Analyzer `validate-policy` on all three documents | — | 0 findings |

The role had **never been used** (`RoleLastUsed` empty), so the three previous builds ran as root.

### 9.2 Owner steps (cannot be done by the agent: MFA codes and secret keys)
1. **Root (console):** enable MFA on the root user. Keep root for break-glass only.
2. **Root (console) → IAM → Users → `posturesec-admin`:**
   - Security credentials → Assign MFA device, named **`posturesec-admin`** (so its ARN matches `mfa_serial`).
   - Create access key (CLI).
   - Then run `aws configure --profile posturesec-admin` yourself (key ID and secret; region `us-east-1`).
3. **Test:** `aws sts get-caller-identity --profile posturesec-tf` (enter the MFA code). Expected ARN: `assumed-role/posturesec-tf-deployer-lab/terraform`. This also warms the 1-hour cache that `posturesec-tf-cached` (Terraform) reads.
4. **Only after step 3 succeeds:**
   - deactivate the root access key used by the `posturesec-deployer` profile and confirm nothing breaks;
   - then delete it and remove that profile.

Profiles `posturesec-admin`, `posturesec-tf` and `posturesec-tf-cached` were added to `~/.aws/config` (backup: `~/.aws/config.bak-inc007-20261202`). No secrets were written.

### 9.3 Terraform reconciliation
- `provider.tf`: state bucket `posturesec-tfstate-955685857950` (same key `eks/terraform.tfstate`), `use_lockfile = true` (S3-native lock, `required_version >= 1.10`), `allowed_account_ids = ["955685857950"]`. This matches `demo/dso-704` and `feature/sprint-7-hands-on`; the other `terraform/` differences on those branches are the INC-007 fixes they lack.
- `secrets.tf`: `data.aws_caller_identity` postcondition, so plan fails unless the caller is `assumed-role/posturesec-tf-deployer-lab/*`. Regex tested: the role → true; root, the admin user and `…-deployer-lab-evil` → false.
- `k8s/external-secrets.yaml`: IRSA ARN `arn:aws:iam::955685857950:role/posturesec-eks-eso-reader`.
- **State history (read-only):**
  - 58 versions;
  - three build-and-destroy cycles (2026-11-27, 11-28 twice, 12-01);
  - the latest version (serial 44) is empty, so the next plan is a full create. No second cluster can result: `eks list-clusters` is empty in every region.

### 9.4 Leftovers in 955685857950 (not created by this work; deletion needs approval)
- 3 orphaned EBS volumes `posturesec-db-pvc`, 10 GiB each, `available`: `vol-0c34dd451a95e63d4`, `vol-0cd553404c8f10b99`, `vol-013af51eceff1f916`, about $2.40/month in total.
  - The cause is `reclaimPolicy: Retain`: destroying the cluster never deletes them.
  - They hold old Postgres data written while the leaked password was in use.
- 4 customer KMS keys in `PendingDeletion` (ends automatically).
- The unused DynamoDB lock table `posturesec-tf-lock`, now superseded by the S3 lock.

### 9.5 Root bootstrap (owner authorisation, 2026-12-02)
Verified with the root profile (read-only, plus the IAM changes in 9.1):
- account `955685857950`;
- root MFA **off**, root access keys **present** (1);
- `posturesec-admin` is in `posturesec-admins` (AdministratorAccess + require-mfa) with no MFA device and no key;
- role trust = `user/posturesec-admin` + MFA.

The two remaining bootstrap steps are owner-run by necessity, not by choice:
- **Root MFA**: AWS supports enabling it only in the console (root has no IAM user name for `enable-mfa-device`).
- **`posturesec-admin` MFA + access key**: enrolment needs two TOTP codes from the owner's authenticator, and the secret key must not pass through the agent. `deploy/iam/bootstrap-admin-mfa.ps1` (owner-run):
  - creates and enables the MFA device;
  - deletes the QR (MFA seed) file;
  - stores the key in profile `posturesec-admin` without printing it;
  - proves `posturesec-tf` resolves to `assumed-role/posturesec-tf-deployer-lab/…`.

Root key removal happens only after that proof, and after `posturesec-admin` alone can run `iam get-account-summary` with MFA. Sequence: deactivate, verify, then delete.

## 10. Terraform plan for approval (2026-12-02, owner-authorised root planning)

### 10.1 Identity and actions
- **Identity:** `arn:aws:iam::955685857950:root` (profile `posturesec-deployer`), as explicitly authorised for planning only. Credentials were never printed or written anywhere new.
- **Source:** this branch at `0f695f4`. The plan ran from a scratch copy of `terraform/` that differs from Git **only** by removing the root-guard postcondition on `data.aws_caller_identity`; the committed guard is unchanged.
- **Backend:** `terraform init -reconfigure` read the existing S3 state (serial 44, 0 resources). `terraform plan -lock=false -out` was used to avoid the S3 lock-file write. Afterwards the state object was confirmed unchanged (794 bytes, 2026-12-01T20:42:25Z) and no lock object was created.
- **Nothing was created, changed or destroyed in AWS.** Read-only calls: STS, EKS, S3/DynamoDB list/scan, the Pricing API, SSM public AMI parameter, `ec2:Describe*`, CloudTrail/GuardDuty listing.
- **Evidence:** `docs/warroom/evidence/inc-007-terraform-plan-2026-12-02.txt` (full plan) and `.addresses.txt` (71 addresses). gitleaks: no leaks.

### 10.2 Plan: **71 to add, 0 to change, 0 to destroy** (9 data reads)
| Area | Resources |
|---|---|
| Networking | 1 VPC `10.0.0.0/16`; 6 subnets (3 private /20, 3 public /24, us-east-1a/b/c, no auto public IP); IGW; **1 NAT gateway + 1 EIP**; 2 route tables + 2 routes + 6 associations; default NACL/RT/SG adopted |
| EKS | Cluster `posturesec-eks` **1.32**, API+audit+authenticator+controllerManager+scheduler logs, secrets envelope-encrypted with a module KMS key (rotation on), `API_AND_CONFIG_MAP`; endpoint private **and public `0.0.0.0/0`**; OIDC provider; 1 access entry + `AmazonEKSClusterAdminPolicy` for the **planning caller**; add-ons vpc-cni, kube-proxy, coredns, aws-ebs-csi-driver `v1.69.0-eksbuild.1` (IRSA) |
| Compute | 1 managed node group: **2× t3.medium on-demand** (min 2 / max 4), AL2023, launch template with IMDSv2 required (hop limit 2); 2 SGs + 11 SG rules (cluster↔node only, no `0.0.0.0/0` ingress) |
| IAM | Roles: cluster, node group, `posturesec-eks-ebs-csi`, `posturesec-eks-eso-reader`; 2 policies (cluster encryption + cluster); 8 attachments; 1 inline (ESO read) |
| KMS | EKS secrets key + alias; `alias/posture/dev/secrets` key + key-ARN-scoped policy (rotation on, 30-day window) |
| Secrets Manager | `posture/dev/database`, `posture/dev/ghcr`: **containers only, no value** (no `secret_string` in the plan), CMK, 7-day recovery |
| Logging | `/aws/eks/posturesec-eks/cluster`, 90-day retention (not KMS-encrypted) |
| Load balancing | **None** (the frontend Service is NodePort) |
| Not in Terraform | ESO (`argocd/application-external-secrets.yaml`), Argo CD (`argocd/install.yaml`), app manifests, the 10 GiB DB PVC (created by the EBS CSI driver) |

### 10.3 Cost (AWS Pricing API, us-east-1, retrieved 2026-12-02; 730 h/month)
| Item | Unit price | Monthly |
|---|---|---|
| EKS control plane | $0.10/h | $73.00 |
| 2× t3.medium | $0.0416/h each | $60.74 |
| NAT gateway | $0.045/h + $0.045/GB | $32.85 + about $0.25–0.90 (5–20 GB, mostly image pulls) |
| Public IPv4 (NAT EIP) | $0.005/h | $3.65 |
| EBS gp3: 2× 20 GiB node roots + 10 GiB PVC | $0.08/GB-mo | $4.00 |
| KMS: 2 keys | $1/key-version-month | $2.00 (rises to at most $6 as yearly rotations add versions) |
| CloudWatch Logs (control plane) | $0.50/GB ingest, $0.03/GB-mo | about $0.50–2.50 (1–5 GB, estimate) |
| Secrets Manager | $0.40/secret + $0.05/10k calls | $0.82 |
| KMS / Secrets Manager API calls | $0.03/10k / $0.05/10k | < $0.05 |
| **Total** | | **≈ $178–180/month ≈ $0.245/h ≈ $5.90/day** |

- **Upfront:** none.
- **One-day test window:** about $6; a week about $41.
- **Already billing, outside the plan:** 3 orphaned 10 GiB volumes, $2.40/month.

### 10.4 Security review of the plan
| # | Finding | Severity | Recommendation (not applied; changes the plan) |
|---|---|---|---|
| 1 | Access entry is for the planning caller, `root`, so root would be cluster admin | **High, blocks this exact plan** | Do **not** apply this root-made plan. Apply only from a fresh plan made as `assumed-role/posturesec-tf-deployer-lab` (the committed guard enforces this). Only that one resource's principal changes |
| 2 | Worker root volumes **unencrypted**: account EBS encryption by default is off, AMI is 20 GiB gp3 `Encrypted=false`, and the module ignores `disk_size`/`disk_type` with its custom launch template | High | Add `block_device_mappings` (gp3, 20 GiB, `encrypted = true`) to the node group, and/or enable account EBS encryption by default |
| 3 | Public API endpoint `0.0.0.0/0` (CI already skips `CKV_AWS_39`) | Medium | Set `cluster_endpoint_public_access_cidrs` to the lab egress IP(s) |
| 4 | Deployer role can create `posturesec*` roles with any policy (effective admin-equivalent) | Medium (only MFA admin can assume) | Require a permissions boundary on `iam:CreateRole` and pass it to the modules |
| 5 | No CloudTrail trail and no GuardDuty in the account | Medium | One multi-region trail to the existing encrypted bucket pattern; GuardDuty (about $4+/month) |
| 6 | Root access keys present; root MFA off | **High, owner** | §9.2 / §9.5; then delete the root key |
| 7 | Control-plane log group not KMS-encrypted | Low | Optional `cloudwatch_log_group_kms_key_id` |
| 8 | Single NAT (AZ single point of failure) | Low (dev) | Accept for dev |
| 9 | `CKV2_AWS_57` secrets without automatic rotation | Owner decision | Exception with manual DSO-705 rotation, or a rotation design |

### 10.5 Rollback
- `terraform destroy` as the deployer role. The state is versioned and stays in the same bucket.
- What destroy leaves behind:
  - the KMS keys enter a 30-day pending deletion;
  - the secrets enter a 7-day recovery window, so their names are blocked for 7 days;
  - **the PVC's EBS volume survives**, because of `reclaimPolicy: Retain`, as happened 3 times already. Delete the PVC or volume deliberately before destroy.
- No production data is involved.

### 10.6 Approval checklist (before any apply)
1. Bootstrap completed (§9.5): root MFA, `posturesec-admin` MFA + key, `posturesec-tf` returns the role ARN.
2. Decide on findings 2–3. If accepted, I change the config, re-run Checkov and produce a new plan.
3. Re-plan as the deployer role (`AWS_PROFILE=posturesec-tf-cached terraform plan -out tfplan`). Approve **that** plan (expected 71 to add; only the access-entry principal differs).
4. Then `terraform apply tfplan` with the state lock on (writes `eks/terraform.tfstate.tflock`).

## 11. Authorised lab deployment and end-to-end results (2026-12-02)

The owner authorised deployment with the existing root credentials in the lab, and deferred root MFA and secret rotation. Account `955685857950`, `us-east-1`.

Evidence labels:
- **MEASURED**: read back from AWS or Kubernetes.
- **TESTED**: a positive and a negative case were exercised.
- **STATIC_INSPECTION**: read from code or config.
- **INFERRED**: deduced, not observed.
- **UNVERIFIED**: not done.

Commands: `INC-007-OPERATOR-RUNBOOK.md`. Non-Terraform resources: `INC-007-MANUAL-RESOURCE-INVENTORY.md`.

Root MFA was deferred, so this deployment ran with the root credential under the owner's lab exception, with a Terraform guard. **It is not production-ready.**

### 11.1 Plans, checksums and apply
| Step | Result | Evidence |
|---|---|---|
| Plan 1 (root, `allow_root_caller=true`) | 94 add / 0 change / 0 destroy. It contains the original 71 addresses minus the `cluster_creator` access entry and association (replaced by explicit `deployer` and `root` entries), plus 25 approved security resources. | `evidence/inc-007-apply-plan-2026-12-02.*`, sha256 `68d440ff…4b23` |
| Apply 1 | **Failed partway.** CloudWatch Logs rejected a bare KMS key id (`aws_kms_key_policy.key_id` reads back as the id, not the ARN). Nothing was destroyed or replaced. | `evidence/inc-007-apply-2026-12-02.log` |
| Fix | Full key ARNs for the log group and launch template. GuardDuty `ignore_changes` on AWS-reported sub-features: the provider rejects `RDS_DATA_RISK`, and the ForceNew diff would otherwise replace the features on every plan. | commit `5b1d1dc` |
| Plan 2 (resume) | 19 add / 0 change / 0 destroy. Every address is a `create` from plan 1. Checkov unchanged. | `evidence/inc-007-apply-plan-2026-12-02-resume.*`, sha256 `7911ffea…38d8` |
| Apply 2 (checksum checked before apply) | `19 added, 0 changed, 0 destroyed`, exit 0 | `evidence/inc-007-apply-2026-12-02-resume.log` |
| Drift check after apply | `plan -detailed-exitcode` → 0 | MEASURED |

### 11.2 Revised cost (us-east-1 list prices from the AWS Pricing API, 2026-12-02)
| | Original 71-resource plan | Deployed (94) | Type |
|---|---|---|---|
| EKS, 2× t3.medium, NAT + EIP, EBS (2×20 GiB + 10 GiB PVC), Secrets Manager | $175.06 | $175.06 | fixed |
| KMS customer keys ($1/key-month) | 2 → $2.00 | **4** (secrets, EBS, logs, EKS) → **$4.00** | fixed (rises with yearly rotation versions) |
| CloudTrail, first copy of management events | — | $0 | fixed |
| CloudTrail S3 storage, PUTs and KMS calls (bucket key on) | — | ≈ $0.10–0.50 | usage, INFERRED |
| CloudWatch Logs, control plane (90-day retention) | $0.50–2.50 | $0.50–2.50 | usage |
| NAT data | $0.25–0.90 | $0.25–0.90 | usage |
| GuardDuty: 30-day free trial, then mgmt events $4.00/M, EKS audit logs $1.60/M, VPC flow/DNS $1.00/GB, S3 data events $0.80/M | — | $0 during trial; after it ≈ $3–13 (INFERRED volumes: 0.1–0.5 M mgmt events, 1–5 M audit events, 1–3 GB flow/DNS) | usage |
| **Total / month** | **≈ $178–180** | **≈ $180–183 during the trial; ≈ $183–196 after** | |

Per day after the trial ≈ $6.1–6.5. The three orphaned volumes add $2.40/month until removed.

### 11.3 End-to-end validation
| # | Check | Result | Label |
|---|---|---|---|
| 1 | Infrastructure healthy | Cluster `ACTIVE` 1.32. Add-ons vpc-cni, coredns, kube-proxy and ebs-csi `ACTIVE`. No drift. | MEASURED |
| 2 | Nodes Ready | 2/2 `Ready`, AL2023, IMDSv2 required | MEASURED |
| 2a | Worker EBS on the intended CMK, via the launch template | Both root volumes: gp3 20 GiB, `Encrypted=True`, key `alias/posture/dev/ebs` | MEASURED |
| 2b | API endpoint not `0.0.0.0/0` | Private on; public allows only `168.253.117.168/32`. No connection from another IP was attempted. | MEASURED (config) |
| 2c | Permissions boundaries | The 4 Terraform roles carry the workload boundary and the deployer carries its own; boundary simulations pass (runbook §3.5). | MEASURED / TESTED |
| 2d | CloudTrail | Multi-region, global events, log validation, KMS (logs key), logging with no delivery error | MEASURED |
| 2e | GuardDuty us-east-1 | `ENABLED`. EKS audit logs and S3 data events on; paid extras off. | MEASURED |
| 2f | EKS control-plane logs on KMS | Log group on `alias/posture/dev/logs`, 90 days, streams arriving | MEASURED |
| 3 | Workload identity limited to the intended secrets | Reader role can read `posture/dev/database`. `ListSecrets`, other ARNs, `PutSecretValue`, S3 and IAM are denied. Trust accepts only `posturesec/posturesec-secrets-reader` with audience `sts.amazonaws.com`. `kms:Decrypt` works only via Secrets Manager. The ESO controller itself has no AWS role. | TESTED |
| 4 | ESO sync | SecretStore `Valid`. `posturesec-db-secret` `SecretSynced` (3 keys, owned by its ExternalSecret). `ghcr-secret` `SecretSynced` after a forced refresh on 2026-12-03 (`dockerconfigjson`, registry `ghcr.io`, fields `auth password username`; 0 ESO errors since). Before the owner supplied the value it failed closed with `Secret does not exist`. | MEASURED |
| 5 | Backend ↔ DB | DB accepts the ESO-provided credential over `scram-sha-256` and rejects a wrong one. Both backend pods log `DB is ready!` / `Database tables initialized` (the server listens only after `initDB()` succeeds) and created `users`/`sessions`; read-only `GET /api/posts`, which queries Postgres and returns 500 on failure, returns 200 `[]` (runbook §9.5). Writes were not exercised. | TESTED |
| 6 | GHCR pull with `imagePullSecrets` | Without the token, pulls failed closed (`401`; anonymous `403`). With it, backend and frontend `:73922b0` pulled successfully from ghcr.io using `imagePullSecrets: ghcr-secret` (2026-12-03 10:10 UTC). **But the token's scopes are `repo, write:packages`, not `read:packages`** (finding 7), so push and pull credentials are not yet separate. | TESTED (pull) / MEASURED (scope finding) |
| 7 | Pods Ready | DB 1/1, backend 2/2, frontend 2/2 Ready (rollouts complete). Argo CD 7/7 and ESO 3/3 Running. | MEASURED |
| 8 | Backend/frontend connectivity | Through a port-forward to the frontend Service: `/` 200 (app HTML), `/api/health` 200 JSON and `/api/posts` 200 via the nginx `/api/` proxy to `posturesec-backend:5000`, unknown `/api/…` 404; the backend direct also returns 200. Browser-level UI flows were not exercised. | TESTED |
| 9 | PR validation, gates fail closed | Draft PR #65 (`pull_request` run 46951163754) and push run 46950036472: IaC and Secret Scan fail, the aggregator fails, Build & Push is skipped. Findings are unchanged from before this work (plus the 6 known findings on the new security resources). | TESTED |
| 10 | Post-merge publish | Merge to `dev` not authorised | UNVERIFIED |
| 11 | Digest and manifest-bot verification | Running images are backend `sha256:af4b76fb…c251` and frontend `sha256:ff3e111a…d68a`, **identical** to the digests CI run 37035982167 (`dev` push, `73922b0`) published (full values in runbook §9.5). The manifest still references the tag, not the digest; the post-merge publish and manifest bot depend on item 10. | MEASURED (digest match) / UNVERIFIED (bot) |
| 12 | Argo sync | `external-secrets` Synced/Healthy. `posturesec` **Synced/Healthy** at `c4ccdc9` (2026-12-03; it was Degraded until item 6). | MEASURED |
| 13 | Health and logs | Backend logs: startup and DB init only, 0 error-like lines; frontend: probe and test requests all 200, 0 errors. DB: one `FATAL password authentication failed`, which was the deliberate wrong-password test (item 5). ESO: 2 first-reconcile errors (2026-12-02) and the pre-token `ghcr-secret` errors, 0 since the token was stored. Argo CD application controller: 0 errors. | MEASURED |
| 14 | No credentials in Git, state, manifests, logs, CloudTrail, docs or temp files | Every source "not found", with a positive control (runbook §9.4). The credential was never on a command line. Re-run 2026-12-03 with the committed `tests/secrets/inc007_credential_sweep.py` for **both** `posture/dev/database` and `posture/dev/ghcr`: positive control MATCH, every source not found. For the GHCR token this included every local Claude transcript. | TESTED |

### 11.4 Findings raised by the deployment (not fixed: outside the approved scope)
1. **NetworkPolicies are not enforced.** The vpc-cni node agent runs with `--enable-network-policy=false` (MEASURED). The repo's `posturesec-db-allow-backend-only` and `posturesec-backend-allow-frontend-only` have no effect. Fix: vpc-cni `configuration_values` `enableNetworkPolicy=true`, which needs approval.
2. **The DB PVC uses the AWS-managed `aws/ebs` key, not a CMK** (MEASURED). The approved scope was worker volumes. A StorageClass `kmsKeyId` plus a KMS grant for the EBS CSI role would close this.
3. **Root is still the operating identity** (lab exception), and the root access key is still present. `posturesec-admin` has no MFA or key yet (MEASURED). A root `access entry` exists because of `allow_root_caller=true`; a plan without that variable removes it.
4. Checkov: 8 Terraform findings, none suppressed.
   - CKV2_AWS_57 ×2: secret rotation (deferred by the owner).
   - CKV_AWS_252, CKV2_AWS_10: trail SNS / CloudWatch Logs delivery.
   - CKV_AWS_144, CKV_AWS_18, CKV2_AWS_62: trail bucket replication, access logging, notifications.
   - CKV2_AWS_3: GuardDuty organisation; there is no Organization.
   - Plus 31 pre-existing Kubernetes findings.
5. Gitleaks: 4 findings in sprint-7 evidence docs (owner decision, unchanged).
6. The Argo CD initial admin secret still exists. It is not exposed (no Service of type LoadBalancer).
7. **The GHCR pull credential exceeds pull-only** (investigated 2026-12-03, runbook §5.5; no credential changed, the value was never printed). MEASURED: classic PAT, `X-OAuth-Scopes: repo, write:packages`, expiry 2026-12-28, owned by the owner's account, which is org admin and admin on 54 of the 62 repositories it reaches. Documented by GitHub: `read:packages` is the scope for pulling; `write:packages` adds upload; `repo` is full repository control; ticking `write:packages` in the classic-token UI selects `repo` by default. TESTED: the token is not the earlier exposed token (absent from every local transcript; matcher control positive). Conclusion: the stored token is not the minimum for this pull-only use, and the push/pull separation requirement (§1) is not met. How the scopes were chosen is INFERRED (it matches the UI default) and cannot be established from GitHub. Options (owner decision, runbook §5.5): A, a `read:packages`-only token (ideally from a bot account with Read on the two packages); B, public packages with no pull secret; C, recorded risk acceptance until expiry.

### 11.5 Owner actions, in order
1. **GHCR credential: decide between options A, B and C in runbook §5.5** (finding 7). The current token works and stays in place until the owner decides.
2. Run `deploy/iam/bootstrap-admin-mfa.ps1`. Then re-plan as the deployer, without `allow_root_caller`, which removes the root access entry. Then delete the root access keys and enable root MFA.
3. Decide on findings 1–2 and on the orphaned resources (inventory items 9–12).
4. Rotate or delete the Argo CD initial admin secret.
5. Keep draft PR #65 **unmerged** unless a merge to `dev` is separately authorised.
6. After the 2026-12-03 teardown: the Phase B decisions in §12.4 (CloudTrail chain, orphans, GHCR token revocation, Business Support+).

## 12. Closure report: Phase A teardown (2026-12-03)

**Result:** the INC-007 application infrastructure is destroyed and verified. The CloudTrail audit chain, the
Terraform state backend, the IAM admin path and every item of uncertain ownership were **kept**. Nothing in
GitHub was changed except this documentation commit. This is not a production-readiness statement.
Evidence: `docs/warroom/evidence/inc-007-teardown-2026-12-03-record.txt` (all checks below, verbatim),
`inc-007-destroy-phaseA-2026-12-03.{txt,addresses.txt,tfplan,sha256}` and `inc-007-destroy-phaseA-2026-12-03-apply.log`.
Procedure and recreation steps: runbook §16.

### 12.1 Approval and plan

| | |
|---|---|
| Approved by | Owner, in chat on 2026-12-03: Phase A = A1 + A2 + A3, with conditions 1–10 |
| Approved plan | `terraform plan -destroy` with 15 `-target` addresses (runbook §16.2): **0 add, 0 change, 83 destroy** |
| Plan file sha256 | `33d810f4de95ec0cd967bbd58050f3e8ceb4840646d1f2c666517db8eb70455c` (re-checked immediately before apply: match) |
| Fresh re-plan before apply | 0 / 0 / 83, **identical address and action set** (0 differences). Re-plan file not applied. |
| Pre-checks (MEASURED 12:58:27 UTC) | Account `955685857950`, region `us-east-1`, provider `allowed_account_ids` pinned, workspace `default`, backend `eks/terraform.tfstate`, 94 managed state entries |
| Excluded on purpose | The 11-resource CloudTrail chain (trail, trail bucket and 6 bucket configs, logs CMK, alias, key policy). It records the teardown itself; deleting it needs a separate owner decision. |
| Not used | `terraform destroy`, `-auto-approve`, any manual AWS delete other than A3 |

### 12.2 Execution (UTC)

| Step | Time | Action | Result (MEASURED) |
|---|---|---|---|
| A1 | 12:57:12–12:58:14 | `kubectl -n argocd delete application posturesec`, then `external-secrets` (finalizer cascade) | Both deleted; `posturesec` namespace gone; PV `pvc-247b…` **Released** (Retain), volume `vol-0fe3e549108fc0653` `available` |
| Pre-checks | 12:58:27–13:00 | Identity, region, workspace, state count, checksum, fresh re-plan comparison | All PASS |
| A2 | 13:01:28–13:13:09 | `terraform apply -input=false inc007-destroy-phaseA.tfplan` (the saved, approved plan) | `Apply complete! Resources: 0 added, 0 changed, 83 destroyed.`, exit 0. Node group 8m9s, cluster 2m47s, NAT 1m2s |
| Verify | 13:13:42–13:19:10 | Direct describe calls per resource (record file) | All destroyed resources NotFound / deleted / PendingDeletion; all retained resources present |
| A3 | 13:20:35 | Guarded `aws ec2 delete-volume vol-0fe3e549108fc0653`: runs only if `available`, 0 attachments and PV tag `pvc-247b280d-…`, with the cluster ResourceNotFound and 0 running instances | Deleted; `wait volume-deleted` OK; describe → `InvalidVolume.NotFound`. The DB on it held 0 rows (MEASURED on 2026-12-03 before teardown). |

### 12.3 Destroyed (83 Terraform resources plus EKS-owned and controller-owned resources)

| Area | Resources | Verification (MEASURED) |
|---|---|---|
| EKS | Cluster `posturesec-eks`, managed node group, launch template `lt-0bcaf4a2aa9153af1`, 4 add-ons, access entries, OIDC provider, cluster and node SGs with rules, log group `/aws/eks/posturesec-eks/cluster` | `describe-cluster` → ResourceNotFoundException; `list-clusters` empty; no OIDC providers; no `/aws/eks` log groups |
| EKS-owned | Instances `i-0a8714bace57c1de6`, `i-08216542433f68a20`; root volumes `vol-05bb67355d4814abf`, `vol-0b125450f41f085f8`; EKS launch template `lt-044d1644e0d9814ed`; instance profile; 6 ENIs; SG `sg-006385651ec4f6585` | Instances `terminated`; volumes, LT, ENIs and SG NotFound; no instance profiles |
| Network | VPC `vpc-0338a2fa0b810d71d`, 6 subnets, route tables, IGW `igw-0c86e7d5549523a9d`, NAT `nat-0befa3552ddae3c49`, EIP `eipalloc-01155c8265405c1e8` (44.193.52.177) | VPC and IGW NotFound; NAT `deleted`; no EIPs in the region; only the default VPC remains |
| IAM | Roles `posturesec-eks-cluster-…`, `posturesec-eks-ng-…`, `posturesec-eks-ebs-csi`, `posturesec-eks-eso-reader` and their policies | Only `posturesec-tf-deployer-lab` matches `posturesec*` |
| KMS | `00fd8f5f-…` (EKS cluster), `bdc476a2-…` (EBS), `7c1c2d19-…` (secrets) and their aliases | `PendingDeletion`; AWS deletes them on 2027-01-02 (13:01–13:13 UTC). Recoverable until then with `cancel-key-deletion`. |
| Secrets Manager | `posture/dev/database`, `posture/dev/ghcr` (containers and values) | Scheduled for deletion on 2026-12-03 13:01:54 UTC with a 7-day recovery window: purged on or after **2026-12-10 13:02 UTC** |
| GuardDuty | Detector `aa454bda5a6246a0a91c7073fad30ba6` and 6 features | `list-detectors` empty. The detector's findings are deleted with it, so its single finding is recorded here: `Policy:IAMUser/RootCredentialUsage`, severity 2.0 (low), first seen 2026-12-02 18:34:55 UTC. It is the expected signal of the root lab exception (finding 3). |
| In-cluster | Argo Applications `posturesec`, `external-secrets` (A1); Argo CD, ESO and all workloads (with the cluster) | Cluster gone |
| A3 | DB volume `vol-0fe3e549108fc0653` | NotFound |

### 12.4 Retained (verified present after teardown)

| Item | Why kept | Owner action? |
|---|---|---|
| CloudTrail `posturesec-dev-trail` (logging, last delivery 13:14 UTC); bucket `posturesec-cloudtrail-955685857950` (~1,100 object versions); logs CMK `993a64cb-…` (`alias/posture/dev/logs`, Enabled). These are the 11 entries left in Terraform state. | Audit record of the deployment and teardown; outside Phase A by approval | **Yes**: decide retention, then give a separate approval to remove them (the owner should run it; the bucket has no `force_destroy`) |
| `posturesec-tfstate-955685857950`, `posturesec-tf-lock` | Shared backend; other branches use them | No |
| IAM `posturesec-admin`, `posturesec-admins`, `posturesec-tf-deployer-lab`, `posturesec-workload-boundary`, `posturesec-deployer-boundary`; service-linked roles; root access key | Account admin path; out of scope | Yes (inventory items 4–5): MFA bootstrap, then remove the root key |
| EBS `vol-0c34dd451a95e63d4`, `vol-0cd553404c8f10b99`, `vol-013af51eceff1f916`; launch template `lt-01688ce77412df8c8` | Pre-INC-007; ownership uncertain | Yes (inventory items 9–12) |
| KMS keys `37c94b0e-…`, `dc59ec82-…`, `2d5fd93e-…`, `345852f6-…` | Already `PendingDeletion` before this work (12-27 to 12-31) | No |
| Default VPC `vpc-06c1d8f16f9a287fc` | Account default | No |
| GitHub: branch `warroom/inc-007-secrets-manager-eks-integration` (`b4da199` before this commit), `warroom/inc-007-green-pipeline` @ `896e791`, `dev` @ `73922b0` (unchanged), draft PR #65 open and unmerged, all docs and evidence | Required by the owner | No |
| GHCR classic PAT (GitHub side) | Not an AWS resource; its AWS copy is scheduled for deletion | **Yes**: revoke at github.com (closes finding 7); otherwise it expires on 2026-12-28 |
| Workstation: kubeconfig context `inc007-posturesec-eks` (now points at a deleted cluster) and the AWS CLI profiles | Not approved for deletion | Optional: `kubectl config delete-context inc007-posturesec-eks` |

### 12.5 Remaining cost

MEASURED (Cost Explorer, UnblendedCost, whole account; AWS marks 12-01 onward as estimated):
11-27 $0.47 · 11-28 $3.75 · 11-29 $0.05 · 11-30 $0.05 · 12-01 $33.58 · 12-02 $4.09 · 12-03 $3.51 (partial).
By service over 11-25 to 12-03: **AWS Business Support+ $29.00** (charged 12-01; account-level, not INC-007), EKS $10.54,
tax $2.87, EC2-Other $1.74, EC2 compute $1.20, VPC $0.09, KMS $0.05, Secrets Manager $0.01, S3 $0.01.
Cost Explorer lags by up to 24 hours, so the teardown day is not yet complete in it.

ESTIMATED run rate after Phase A (us-east-1 list prices, 730 h/month):

| Item | $/month |
|---|---|
| 3 orphan gp3 volumes, 30 GiB × $0.08 | 2.40 |
| Logs CMK `993a64cb-…` | 1.00 |
| CloudTrail: the first management-event trail is free; S3 storage (~6 MB) and KMS requests for log delivery | ≈ 0.05–0.25 |
| State bucket and lock table | ≈ 0.01 |
| **Subtotal, INC-007 remnants** | **≈ 3.50–3.70** (was ≈ $180–196) |
| UNVERIFIED: 7 keys and 2 secrets pending deletion | At most $1 per key and $0.40 per secret per month, prorated to the deletion date, if AWS bills during the waiting period. Not checked against the pricing page. |
| AWS Business Support+ (MEASURED $29.00 on 12-01; account-level, not part of INC-007) | Owner decision; larger than everything else left |

### 12.6 Recreating the environment

Runbook §16.8 has the commands. In outline:
1. From this branch, run a Terraform plan reviewed as in §10–11. Expect about **83 to add**, because the CloudTrail chain still exists.
2. Apply the saved plan.
3. Store both secret values (runbook §5.2, §5.4).
4. Install Argo CD, ESO and the Application (runbook §7.3–7.5).
5. Repeat the E2E tests (§9).

The two secret names cannot be re-created before the recovery window ends on 2026-12-10 unless the owner first restores or purges them.
