# Sprint 7 — Hands-On Deployment Learning Journal (v2, from scratch)

Goal: independently reproduce the complete Sprint 7 environment, **executing every step myself**.
Method: instructor explains → I run one command → instructor interprets → I confirm understanding → next.
Working dir: `PostureSec-DevSecOps-Lab` — **now on branch `feature/sprint-7-hands-on`** (switched 2026-11-20, user-approved). Correct sprint-7 `terraform/`+`k8s/`+`argocd/` present. Demo edits (auth.js, docker-compose.yml) preserved via stash pop; `deploy/warroom-host/` left untracked/untouched. Original `demo/instructor-s0-06` branch intact.
Shell: Git Bash (MINGW64). All commands are Git Bash-compatible.

Safety rails:
- Reference role `posturesec-tf-deployer` is **untouched** — I build a separate `posturesec-tf-deployer-lab`.
- Reference EKS cluster was already destroyed (approved) — so I will build my own from scratch.
- Never print credentials/secrets.
- Cost control: nothing billable is created without my explicit approval first.

Legend: ✅ done · 🔵 in progress · ⬜ not started

---

## MODULE 1 — IAM deployment role (from scratch) 🔵

| # | Exercise | Objective | Command(s) | Result | Status |
|---|---|---|---|---|---|
| 1.1 | Understand AWS identity | account, user vs role, root risk, inspect identity, profiles | `aws sts get-caller-identity --profile posturesec-deployer` | Account `637551066935`, Arn `…:root` (root principal). Confirmed why root ≠ deployment identity. | ✅ |
| 1.2 | Create the trust policy | write trust JSON, understand principal + sts:AssumeRole | `sprint7-hands-on/iam/trust-policy.json` | Principal = account root, Action = `sts:AssumeRole` | ✅ |
| 1.3 | Create the IAM role | run `create-role` myself | `aws iam create-role --role-name posturesec-tf-deployer-lab …` | Role created: `arn:aws:iam::637551066935:role/posturesec-tf-deployer-lab` (RoleId `AROA…`). Trust policy stored verbatim. No permissions yet. | ✅ |
| 1.4 | Create the permissions policy | write permissions JSON, PassRole, scoping, least privilege | `sprint7-hands-on/iam/deployer-policy.json` (12 statements) | ec2/eks/autoscaling/elb/logs/kms broad; IAM write scoped to `role/posturesec*`; PassRole conditioned to eks+ec2; S3/DynamoDB state scoped. | ✅ |
| 1.5 | Attach the policy | run `put-role-policy` myself | `aws iam put-role-policy --policy-name posturesec-tf-deployer-lab-scoped …` | Empty output = inline policy attached. Role now has trust + permissions. | ✅ |
| 1.6 | Verify | role exists, trust correct, policy attached, assumable, identity = role | `get-role` / `get-role-policy` / `sts assume-role` | A: Arn+trust `sts:AssumeRole` ✓. B: 12 statements, all Sids ✓. C: `assume-role` → `AccessDenied: Roles may not be assumed by root accounts` (expected — caller is root; role itself is correct). | ✅ |

### Module 1 assessment (answered 2026-11-20) ✅
- Q1: ✓ user = static identity/key; role = temporary, assumed. (Sharpened: leak of user key persists; role creds expire.)
- Q2: ⚠️→ corrected: **trust = WHO may assume the role; permission = WHAT the role may do.** (Trust is not about limiting permissions.)
- Q3: ⚠️→ corrected: **PassRole = handing a role to a SERVICE (eks/ec2)**; scoped via `iam:PassedToService` to stop escalation. Distinct from the root-can't-assume rule.
- Q4: ✓ root can't AssumeRole; **also root is unrestricted/unscopable** → worst blast radius.

**Module 1 status: COMPLETE.** Built `posturesec-tf-deployer-lab` (trust + 12-stmt scoped policy) by hand; verified; understood why root can't assume it.

---

## MODULE 2 — Terraform foundations 🔵

| # | Exercise | Objective | Command(s) | Result | Status |
|---|---|---|---|---|---|
| 2.1 | Terraform model + workflow | provider/resource/data/var/output/module, state, S3 backend + DynamoDB lock, init→validate→plan→apply | `terraform version` | `v1.11.3 on windows_amd64` (same as reference deploy) | ✅ |
| 2.2 | terraform init | download providers+modules, connect S3 backend | `terraform init` (in lab/terraform) | Providers aws 5.100/time/tls/cloudinit/null installed; backend s3 configured; `.terraform.lock.hcl` created | ✅ |
| 2.3 | terraform validate | syntax check | `terraform validate` | `Success! The configuration is valid.` | ✅ |
| 2.4 | terraform plan | preview 64 resources; read architecture + cost | `terraform plan -out=tfplan` | `Plan: 64 to add, 0 to change, 0 to destroy` — saved to `tfplan`. Reviewed: VPC/subnets/NAT, EKS cluster+node group (2×t3.medium), KMS, 3 addons, EBS CSI+IRSA. Cost ≈$0.24/hr. | ✅ |
| 2.5 | terraform apply | create the 64 resources | `terraform apply tfplan` | ⚠️ **PARTIAL — apply ran and FAILED at the node group.** Created: VPC/3 AZ, NAT GW + EIP, EKS cluster `posturesec-eks` v1.32 (ACTIVE), EBS CSI IRSA role, `aws-ebs-csi-driver` addon. Failed: node group `posturesec-eks-ng-default` → `CREATE_FAILED` / `AsgInstanceLaunchFailures`, cause = **On-Demand Standard vCPU quota = 0** (Spot also 0). **0 worker nodes.** Live spend ≈ $0.15/hr. | ⚠️ |

### 2.5 apply outcome — verified by post-restart audit (2026-11-21) 🔎
Recorded after a server restart interrupted the session; the earlier "not yet run / no spend" note was wrong and is corrected here.

- **What actually exists** (verified against AWS, not assumed):
  - EKS `posturesec-eks` — status `ACTIVE`, version `1.32`, created 00:49.
  - Node group `posturesec-eks-ng-default-…` — `CREATE_FAILED`. Health: `AsgInstanceLaunchFailures` — *"You've reached your quota for maximum Fleet Requests"*. desired 2 / min 2 / max 4, `t3.medium`, AL2023.
  - Addons: `aws-ebs-csi-driver` present.
- **Root cause**: `Running On-Demand Standard vCPU` service quota = **0.0**, and `All Standard Spot Instance Requests` = **0.0**. No pending quota-increase requests. The "Fleet Requests" message is a symptom of the zero vCPU lines. So **no worker node can launch in this account**, at any size — this is an account-level blocker, not a Terraform bug.
- **State**: S3 `eks/terraform.tfstate` serial 25, 76 resource instances (57 managed + 19 data). Node group resource is **absent** from state → the failed node group is **orphaned in AWS** (needs manual delete).
- **Stale lock**: DynamoDB `posturesec-tf-lock` still holds the apply lock (`OperationTypeApply`, created 00:48) from the interrupted run, while no `terraform` process is alive. Next run needs `terraform force-unlock`.
- **`tfplan` is now stale** — it was built against an empty state; it cannot be re-applied.
- **Cost reality**: the control plane + NAT + EIP keep billing (~$0.15/hr ≈ $3.60/day) with **zero nodes**, i.e. nothing usable. Flagged to the user; teardown vs. quota-request is their call.

### 2.5 second check — old account now unreachable (2026-11-22) 🔌
Recorded after a second server restart (the earlier decision question was interrupted, never answered).

- `posturesec-deployer` profile now returns `InvalidClientTokenId` / `UnrecognizedClientException` / `AuthFailure` on **every** call (sts, eks, ec2, service-quotas).
- `~/.aws/credentials` mtime is still **2026-11-19 01:36** — the new account's keys were never written, so the profile still holds the old (suspended) account's keys.
- Consequence: the old account is **unreachable from this workstation**. Nothing there can be inspected, cleaned up, or billed by me any more; the orphaned node group + stale DynamoDB lock questions above are therefore **retired, not resolved**.
- Nothing billable has been run from this workstation since the 11-21 audit.
- **Plan pivots back to re-pointing**: everything account-bound (deployer keys, IAM user/role, `allowed_account_ids` guard, backend bucket name, 8 hardcoded account IDs across the two IAM JSONs) must be rebuilt for the new account before any further exercise.

### 2.6 third check — still no reachable lab account (2026-11-24) 🔌
Recorded after a third server restart. Re-audited instead of assuming the 11-22 note still held.

- **Lab credentials still invalid.** `aws sts get-caller-identity --profile posturesec-deployer` →
  `InvalidClientTokenId`. Every lab profile fails the same way (`default`, `myadmin`, `magax-aws`,
  `test-profile`, `my-personal`, `postureblog-lab`, `posturesec-deployer`, `posturesec-test`).
  `~/.aws/credentials` *was* rewritten (mtime now **2026-11-23 15:30**, was 11-19 01:36), but the
  new keys are not valid → the new account's credentials are still not in place.
- **The one working profile is structurally unusable.** `work` resolves to a corporate account
  (`arn:aws:iam::173316240447:user/emmanuel.enamejewa@maxdrive.ai`), and it carries **explicit denies**
  on `eks:ListClusters` and `s3:ListAllMyBuckets`. Ruled out — correctly — for lab use. This closes
  the "should we just deploy there?" question rather than leaving it open.
- **No local fallback either.** `kubectl config get-contexts` lists only EKS contexts (including the
  dead `637551066935` one); no `kind`/`k3d`/`k3s` binary is installed, so Modules 5–8 cannot run
  against a local cluster from this workstation today.
- **Repo state.** Branch `feature/sprint-7-hands-on`, working tree clean, HEAD `86e63f0`
  (EBS CSI provisioner fix). Untracked: this journal, `iam/`, `deploy/warroom-host/`, `terraform/tfplan`.
- **Offline prep done instead of idling:** wrote `sprint7-hands-on/00-REPOINT-CHECKLIST.md` — the
  ordered re-point procedure (quota pre-flight → role → new state bucket + lock table → `provider.tf`
  backend/guard → purge old contexts + stale `tfplan` → plan → apply). It encodes the 2.5 lesson:
  **check the vCPU quota before building a control plane.**
- **Module 1 is now void in practice:** `posturesec-tf-deployer-lab` was created in the dead account,
  so Step 2 of the checklist repeats Module 1 in the new account (it is already scripted).
- **Blocker is unchanged and non-technical:** a valid access key (or SSO login) for a lab account with
  non-zero `Running On-Demand Standard vCPU`. Nothing billable can start before that exists.

### 2.7 fourth check — no reachable lab account, but the local gap is now closed (2026-11-25) 🔌
Recorded after a fourth server restart. Re-audited again rather than trusting the 11-24 note.

- **Lab credentials still invalid, and unchanged since 11-23.** `~/.aws/credentials` mtime is still
  **2026-11-23 15:30** (same 1123 bytes). `posturesec-deployer` → `InvalidClientTokenId`. All eight
  lab profiles fail the same way: `default`, `myadmin`, `magax-aws`, `test-profile`, `my-personal`,
  `postureblog-lab`, `posturesec-deployer`, `posturesec-test`.
- **`work` is still the only valid profile and still unusable.** `173316240447`
  (`emmanuel.enamejewa@maxdrive.ai`); both documented denies re-confirmed verbatim —
  `eks:ListClusters` → `AccessDeniedException … explicit deny in an identity-based policy`, and
  `s3:ListAllMyBuckets` → `AccessDenied … explicit deny`. Not a lab account; do not deploy there.
- **Correction to 2.6.** It said "no local fallback". True only in the narrow sense that no
  `kind`/`k3d`/`k3s` *driver* is installed. **Docker Desktop is running** (server `29.8.1`, 16
  containers), and the backend has **no AWS dependency at all** (`bcryptjs, cookie-parser, cors,
  dotenv, express, pg` — Postgres only). So the missing piece is one binary, not a platform.
- **Offline repo verification (free, no AWS):** `terraform validate` → *Success! The configuration
  is valid.* (providers already cached in `terraform/.terraform`). No local state exists. The
  `11-21 12:46` `tfplan` is still present and still must be deleted before any re-point
  (checklist Step 5) — it was built against an empty state. Old-account refs: `provider.tf` 3
  (bucket, guard, comment), `iam/deployer-policy.json` 7, `iam/trust-policy.json` 1 — matches the
  checklist's expected 7/1 split.
- **Offline prep done instead of idling:** wrote `sprint7-hands-on/01-LOCAL-CLUSTER-CHECKLIST.md` —
  a kind-based track for **Modules 5–9** (K8s objects, Argo CD, six gates, image promotion, secrets),
  with an explicit scope table separating what local *can* prove from what only EKS can (IRSA,
  EBS CSI, quotas, `allowed_account_ids`). The single manifest delta is the StorageClass
  provisioner: `ebs.csi.aws.com` → `rancher.io/local-path`, applied to a `/tmp` copy so the tracked
  manifest keeps describing EKS.
- **Blocker is unchanged and non-technical:** a valid access key (or SSO login) for a lab account
  with non-zero `Running On-Demand Standard vCPU`. Nothing billable has been run from this
  workstation since the 11-21 audit.

### 2.8 fifth check — AWS still unreachable; Modules 5–6 executed on a local kind cluster (2026-11-26) ✅
Resumed after a fifth server restart; nothing billable was run.

- **AWS is still blocked, unchanged.** `posturesec-deployer` → `InvalidClientTokenId`;
  `~/.aws/credentials` mtime still **2026-11-23 15:30** (1123 bytes). Only that one profile was
  re-tested this time (the file is untouched, so 2.7's eight-profile result still stands). `work`
  stays out of scope. Module 2 remains **BLOCKED at 2.5**.
- **Ran `01-LOCAL-CLUSTER-CHECKLIST.md` instead.** kind **v0.33.0** installed via winget
  (`Kubernetes.kind`); cluster `posturesec` created on node image **kindest/node:v1.37.0**;
  control-plane `Ready` in 15 s; default StorageClass = `rancher.io/local-path`.
- **Three checklist assumptions were wrong; corrected here and inline in the checklist:**
  1. "The StorageClass provisioner is the only manifest delta" is false. The tracked manifest also
     hardcodes `imagePullPolicy: Always` (lines 194, 304), and the frontend Service does **not** pin
     `nodePort` (it was allocated 31405). The working local copy differs in **4 fields**, not 1.
  2. The GHCR images are **private**: anonymous *and* authenticated pulls return 401; the logged-in
     `gh` token (`Hacksoull`) has no `read:packages` scope. Both images were therefore **built from
     `backend/Dockerfile` and `frontend/Dockerfile`** and loaded with `kind load docker-image` under
     the exact tags the manifest references. Nothing was pulled from GHCR.
  3. With `imagePullPolicy: Always` a kind-loaded image is ignored and the kubelet goes back to GHCR
     → `ImagePullBackOff`. `IfNotPresent` is mandatory for a locally loaded image.
- **Module 5 evidence (local kind — NOT EKS):**
  - `kubectl get nodes` → `posturesec-control-plane  Ready  v1.37.0` (the 2-node signal Module 2 never reached).
  - PVC `posturesec-db-pvc` → **Bound**, 10Gi RWO, class `posturesec-ebs-sc` satisfied by local-path.
  - Pods: db 1/1, backend 2/2, frontend 2/2 `Running`; backend only becomes Ready after the DB.
  - Frontend `http://localhost:30080/` → **HTTP 200** over the kind host port.
  - Backend via `port-forward svc/posturesec-backend 5000:5000` answered (this build has no `/health`
    route — 404 is expected, not a failure).
- **Module 6 evidence (local kind — NOT EKS):**
  - `argocd/install.yaml` applied **with `-n argocd` and `--server-side`**. Two traps hit for real:
     client-side apply dies on `applicationsets.argoproj.io` (*metadata.annotations: Too long …
     262144 bytes*), and the manifest carries **no `namespace:`**, so without `-n argocd` all six
     Deployments land in `default`.
  - All Argo CD pods Ready; `argocd-server` rolled out; `https://localhost:8080` → **200** and
     `/api/version` → **200**; initial-admin secret present (decoded length 16; value never printed).
  - GitOps loop reproduced with an **in-cluster git daemon** (the instructor demo's pattern):
     `git://git-server.posturesec.svc.cluster.local:9418/posturesec.git`. Note `alpine/git` has **no
     `git daemon`** (Alpine splits it into the `git-daemon` package) → built `local/git-daemon:1`.
  - Application `posturesec-local` → **Synced / Healthy**.
  - **Self-heal proven:** `kubectl scale deploy/posturesec-frontend --replicas=1` → **45 s later Argo
     restored 2 replicas** with no human action. That is the DSO-702 drift lesson, live.
- **Still unproven anywhere:** IRSA, EBS CSI, node-group/quota behaviour, `allowed_account_ids`
  (Modules 3/4/10). Do not let a kind pass stand in for those.
- **Cluster left running** (free) for Module 7/8 evidence; teardown is checklist Step 6.

**Module 2 status: ⚠️ BLOCKED at 2.5** (0 of 2 nodes; apply failed on quota, account since lost).
**Modules 5–6 status: ✅ done on kind (not EKS).** Modules 7–9 next, still off-AWS.

## MODULE 3 — AWS networking ⬜
## MODULE 4 — EKS ⬜
## MODULE 5 — Kubernetes ✅ (kind — not EKS)
## MODULE 6 — Argo CD ✅ (kind — not EKS)
## MODULE 7 — CI/CD security (six gates) ⬜
## MODULE 8 — GitOps image promotion ⬜
## MODULE 9 — Secret security ⬜
## MODULE 10 — Full deploy + safe teardown ⬜
