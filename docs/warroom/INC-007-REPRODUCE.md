# INC-007: reproduce the EKS deployment end to end

One guide, top to bottom, in **Git Bash**. Every step gives the command, what you should see, and when to
stop. It replaces the walkthrough in the 2026-12-08 handover report, which was written before the
12-08 changes and is out of date in the places listed in [Appendix A](#appendix-a-what-changed-since-the-handover-report).

**Status labels**
- **RAN 12-08:** the command was run against EKS on 2026-12-08, and the result shown is what it printed.
- **RAN kind:** run only on a local kind cluster.
- **NOT RUN:** written from the code and never executed. Treat its expected output as a prediction.

**Cost and approvals**
- From step 4 onwards the run costs about **$6.5/day** (EKS 1.35, 2× t3.medium, NAT). A one-hour run costs about $0.50.
- Each `terraform apply` needs the owner's approval of that plan.
- Steps marked **OWNER** need the owner's own credentials. Nobody else runs them.

**Never print secret values.** Every check below reads names, version stages or HTTP status codes only.

---

## 0. Every new Git Bash window

```bash
R="/c/Users/user/Documents/Organization/POSTURE/DevSecOps-Training/STUDENT-WORK/PostureSec-inc007-secrets-wt"
cd "$R"
export AWS_PROFILE=posturesec-deployer AWS_REGION=us-east-1 AWS_PAGER="" MSYS_NO_PATHCONV=1
K="kubectl --context inc007-posturesec-eks"
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ] && echo "ACCOUNT OK" || echo "WRONG ACCOUNT - STOP"
```
**Expect:** `ACCOUNT OK`.

**If you get `InvalidClientTokenId`:** `AWS_PROFILE` is not set, so the CLI used the `[default]` profile, and AWS rejects that profile's key.

**Every stage starts with `cd "$R"`.** Scripts are run from the repository root, never from `terraform/`. Running from the wrong folder gives `can't open file …\terraform\deploy\…`.

## 1. Prerequisites (once)

| Tool | Check | Needed |
|---|---|---|
| Git, GitHub CLI | `gh auth status` | logged in |
| AWS CLI v2 | `aws --version` | 2.x |
| Terraform | `terraform version` | 1.11.3 |
| kubectl | `kubectl version --client` | **1.34 or newer**. 1.31 is installed; upgrade it in an elevated PowerShell with `choco upgrade kubernetes-cli` |
| Python 3, openssl, curl | `python --version` | for the secret script and the write test |
| Docker, kind, helm | `kind version` | only for the free local stage 3 |

**Do not run `git worktree add -b warroom/inc-007-…`.** The branch and its worktree already exist (`$R`), and that command fails with `a branch named … already exists`. To get up to date:
```bash
cd "$R" && git pull --ff-only && git status --short | wc -l
```
**Expect:** `0`.

## 2. Pre-flight (read-only, free)

```bash
cd "$R"
git rev-parse --abbrev-ref HEAD                                    # warroom/inc-007-secrets-manager-eks-integration
gh run list --branch "$(git rev-parse --abbrev-ref HEAD)" --limit 2 --json headSha,event,conclusion
[ "$(curl -s https://checkip.amazonaws.com)/32" = "$(sed -n 's/.*admin_cidrs *= *\["\([^"]*\)".*/\1/p' terraform/terraform.tfvars)" ] && echo "IP OK" || echo "IP CHANGED - STOP"
aws secretsmanager list-secrets --include-planned-deletion --filters Key=name,Values=posture/dev --query 'SecretList[].[Name,DeletedDate]' --output text
aws eks list-clusters --query clusters --output text
```
**Expect:**
- both CI runs `success`;
- `IP OK`;
- **no output** from `list-secrets`;
- no cluster.

**Stop if:**
- **`list-secrets` prints a name with a date.** The secret is pending deletion, and the apply would fail with "scheduled for deletion". Wait until that date + 7 days. The last teardown blocks the names until **2026-12-15 21:17 UTC**. Purging them sooner is irreversible and needs the owner's approval.
- **`IP CHANGED`.** The EKS API only accepts your old IP. Changing `admin_cidrs` in `terraform/terraform.tfvars` needs a reviewed commit.

## 3. Free local proof (no AWS)

```bash
cd "$R"
PYTHON=python bash tests/secrets/kind_eso_smoke.sh
```
**Expect:** 5 `PASS` lines, then `ALL PASS`. Takes 5–10 minutes; the kind cluster is deleted afterwards.

What this proves: ESO turns a secret into `posturesec-db-secret` (with `backend.env`); the backend connects with it and creates its 4 tables; a missing secret produces nothing.

**Status: NOT RUN since the fix.** The script was out of date after the 12-08 hardening and was fixed on 2026-12-15 (Appendix A). Three runs that day failed before any test code ran: once on a missing Helm cache (fixed with `helm repo update`), twice because kind could not start under load from other containers on this machine. The changed parts were checked without a cluster: every DB volume is still backed, and the `backend.env` check matches the template. Close other Docker workloads before running it. The hardened manifests themselves did pass on kind on 12-08 (`evidence/inc-007-k8s-hardening-kind-2026-12-08.txt`).

## 4. Infrastructure: plan, review, apply (billable)

```bash
cd "$R/terraform"
terraform init -input=false
terraform workspace show                       # default
terraform fmt -check -recursive && terraform validate -no-color
terraform plan -input=false -no-color -var allow_root_caller=true -out=e2e.tfplan > e2e-plan.log
grep '^Plan:' e2e-plan.log
grep -E '^  # .* (will be destroyed|will be updated|must be replaced)' e2e-plan.log
sha256sum e2e.tfplan
```
**Expect:**
- `Plan: 83 to add, 0 to change, 0 to destroy.` (exact count NOT RUN; 12-08 was 98 add + 2 change, before the CloudTrail chain existed);
- the second `grep` prints **nothing**.

**Stop if:**
- anything is destroyed, updated or replaced;
- any `aws_cloudtrail*` resource changes.

**Owner reviews and approves the plan**, then:
```bash
cd "$R/terraform"
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ] \
  && sha256sum -c <<< "<sha from above> *e2e.tfplan" \
  && terraform apply -input=false -no-color e2e.tfplan > e2e-apply.log 2>&1; tail -3 e2e-apply.log
```
**Expect:** `Apply complete! Resources: 83 added, 0 changed, 0 destroyed.` Takes about 25 minutes.
- Never use `-auto-approve` or `terraform destroy`.
- `e2e.tfplan` and the logs stay out of Git.

**Check AWS directly** (RAN 12-08):
```bash
aws eks describe-cluster --name posturesec-eks --query 'cluster.[status,version,resourcesVpcConfig.publicAccessCidrs]' --output text
aws eks list-addons --cluster-name posturesec-eks --query addons --output text
aws eks update-kubeconfig --name posturesec-eks --alias inc007-posturesec-eks
$K get nodes
```
**Expect:**
- `ACTIVE 1.35 <your-ip>/32`;
- `aws-ebs-csi-driver coredns kube-proxy vpc-cni`;
- 2 nodes `Ready`.

## 5. Secrets

**5.1 Database credential.** Generated, never displayed. RAN 12-08.
```bash
cd "$R"
python deploy/secrets/put_database_secret.py --if-empty
aws secretsmanager describe-secret --secret-id posture/dev/database --query VersionIdsToStages
ls "${TEMP:-/tmp}" | grep -c '^inc007-db-'
```
**Expect:**
- `posture/dev/database: new version stored (AWSCURRENT); value not displayed.`;
- one version with `AWSCURRENT`;
- `0`.

**If you get `describe-secret failed`:** step 4 has not run, so the empty secret doesn't exist yet.

**5.2 GHCR pull credential (OWNER).** Run it in a **PowerShell** window; Git Bash can't hide the prompt:
```powershell
Set-Location C:\Users\user\Documents\Organization\POSTURE\DevSecOps-Training\STUDENT-WORK\PostureSec-inc007-secrets-wt
powershell -ExecutionPolicy Bypass -File deploy\secrets\put-ghcr-pull-secret.ps1
```
- It asks for `<GHCR_USERNAME>`, then `<GHCR_TOKEN>` (hidden).
- The token needs `read:packages` only.
- **Expect:** `posture/dev/ghcr updated (value not displayed)`.

## 6. GitOps platform: Argo CD and External Secrets (RAN 12-08)

```bash
cd "$R"
set -e
$K apply -f argocd/namespace.yaml
$K apply --server-side -n argocd -f argocd/install.yaml
for d in argocd-server argocd-repo-server argocd-applicationset-controller argocd-dex-server argocd-redis argocd-notifications-controller; do
  $K -n argocd rollout status deploy/$d --timeout=300s; done
$K -n argocd rollout status statefulset/argocd-application-controller --timeout=300s
$K apply -f argocd/application-external-secrets.yaml
until [ "$($K -n argocd get application external-secrets -o jsonpath='{.status.health.status}')" = Healthy ]; do sleep 10; done
set +e
$K apply -f k8s/namespace.yaml
$K apply -f k8s/external-secrets.yaml
sleep 20; $K -n posturesec get secretstore,externalsecret
$K -n posturesec get secret posturesec-db-secret -o go-template='{{range $k,$v := .data}}{{$k}}{{"\n"}}{{end}}'
```
**Expect:**
- 7 Argo CD pods ready;
- SecretStore `Valid`;
- both ExternalSecrets `SecretSynced`;
- the key **names** `POSTGRES_DB POSTGRES_PASSWORD POSTGRES_USER backend.env`.

`ghcr-secret` shows `SecretSyncedError` until step 5.2 is done. After 5.2, force a refresh:
```bash
$K -n posturesec annotate externalsecret ghcr-secret force-sync=$(date +%s) --overwrite
```

**If you see `no such host` during the Argo CD install:** that's a transient DNS failure. Run the block again. `set -e` stops it at the first error.

## 7. Deploy the application

Pick **one** path. `argocd/application-posturesec.yaml` follows `dev`, but `dev` does **not** contain the INC-007 manifests until PR #65 is merged. Today `dev` has no ExternalSecrets, no hardening, and images by tag (`:ab0403d`). Applying the file unchanged before the merge deploys the old app.

**7A: before PR #65 is merged.** Follow the INC-007 branch, as on 12-02. This is a local override of the Application object; nothing in Git changes. NOT RUN in this form.
```bash
cd "$R"
sed 's#targetRevision: dev.*#targetRevision: warroom/inc-007-secrets-manager-eks-integration#' argocd/application-posturesec.yaml | $K apply -f -
```
The branch pins the `73922b0` images by digest. These were built on 2026-10-02 by the old pipeline. They ran on EKS on 12-03, but **never under the hardened settings** (UID 10001, read-only root file system).
- **If** pods `CrashLoopBackOff` with `EACCES` or `Read-only file system` in `$K -n posturesec logs`: stop. Path 7B is the fix.
- **Do not** relax the security context.

**7B: after PR #65 is merged** (reviewer or ruleset bypass user).
1. CI publishes new images.
2. A reviewed PR pins their digests on `dev`, because the ruleset blocks the CI bot.
3. Then:
```bash
cd "$R"
$K apply -f argocd/application-posturesec.yaml
```

**Both paths, then wait:**
```bash
$K -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision
$K -n posturesec get pods,pvc
```
**Expect:**
- `posturesec Synced Healthy <commit>`;
- db 1/1, backend 2/2, frontend 2/2 `Running`;
- PVC `Bound`.

`Synced` alone is not success. Step 8 is.

## 8. Verify the deployed app (NOT RUN on EKS; RAN kind 12-08 for 8.1)

**8.1 Runtime and security**
```bash
for d in posturesec-db posturesec-backend posturesec-frontend; do $K -n posturesec exec deploy/$d -- id -u; done
$K -n posturesec exec deploy/posturesec-backend -- sh -c 'touch /probe' ; echo "exit $?"
$K get ns posturesec -o jsonpath='{.metadata.labels}{"\n"}'
$K -n posturesec get events --field-selector type=Warning
```
**Expect:**
- `10001` three times;
- `Read-only file system` and a non-zero exit;
- labels with `enforce":"restricted`;
- no new warnings.

**8.2 HTTP read path** through a port-forward:
```bash
$K -n posturesec port-forward svc/posturesec-frontend 8080:80 >/dev/null 2>&1 & PF=$!; sleep 3
B=http://127.0.0.1:8080
for p in / /api/health /api/posts /api/does-not-exist; do echo "$p $(curl -s -o /dev/null -w '%{http_code}' $B$p)"; done
```
**Expect:** `200 200 200 404`.

**8.3 Write path.** A throwaway user; the password is random and never printed.
```bash
EMAIL="e2e-$(date +%s)@example.test"; TPW=$(openssl rand -hex 16); J=$(mktemp)
H='Content-Type: application/json'; CRED="{\"email\":\"$EMAIL\",\"password\":\"$TPW\"}"
echo "register $(curl -s -o /dev/null -w '%{http_code}' -H "$H" -d "$CRED" $B/api/auth/register)"           # 201
echo "dup      $(curl -s -o /dev/null -w '%{http_code}' -H "$H" -d "$CRED" $B/api/auth/register)"           # 409
echo "login    $(curl -s -o /dev/null -w '%{http_code}' -c "$J" -H "$H" -d "$CRED" $B/api/auth/login)"     # 200
echo "me       $(curl -s -o /dev/null -w '%{http_code}' -b "$J" $B/api/auth/me)"                           # 200
echo "post     $(curl -s -o /dev/null -w '%{http_code}' -b "$J" -H "$H" -d '{"title":"e2e","content":"hello","author":"e2e"}' $B/api/posts)"  # 201
echo "anon     $(curl -s -o /dev/null -w '%{http_code}' -H "$H" -d '{"title":"x","content":"x"}' $B/api/posts)"                         # 401
rm -f "$J"; unset TPW CRED
```

**8.4 Secret path and least privilege**
```bash
cd "$R"
bash tests/secrets/inc007_irsa_test.sh inc007-posturesec-eks            # 2 allowed reads, 5 denied calls
python -I tests/secrets/inc007_credential_sweep.py --secret database    # positive control MATCH, every other source "not found"
```

**8.5 Browser:** open `http://127.0.0.1:8080` while the port-forward runs, then sign up, log in and create a post. Stop the port-forward with `kill $PF`.

Record what each command actually printed in a new evidence file under `docs/warroom/evidence/`. Copy its layout from `inc-007-eks-redeployment-manual-validation.md`.

## 9. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `InvalidClientTokenId` | `AWS_PROFILE` not set | step 0 |
| `can't open file …\terraform\deploy\…` | you are in `terraform/` | `cd "$R"` |
| `a branch named … already exists` | branch and worktree exist | `cd "$R"`, do not recreate |
| apply: secret `scheduled for deletion` | name still in its 7-day window | wait, or owner-approved purge |
| `describe-secret failed` in 5.1 | step 4 not applied | apply first |
| 5.1: `scheduled for deletion … Nothing written` (before 2026-12-15 the script wrongly said `already has a value`) | the secret is the deleted one from the last teardown, still in its 7-day window | wait for the date + 7 days, run step 4, then 5.1 |
| step 3: `helm … no cached repo found` | a local Helm repo has no cached index | `helm repo update`, then re-run |
| pods `ImagePullBackOff` / 401 | `ghcr-secret` not synced | step 5.2, then force-sync |
| `posturesec-db` pod restarts during first start | initdb still running | the `startupProbe` allows 5 min; wait |
| backend `CrashLoopBackOff`, password auth failed | DB secret changed after initdb | runbook §5.3 (`ALTER USER`), or delete the PVC on a lab run |
| pod rejected: `violates PodSecurity "restricted"` | a spec weakened the security context | fix the spec in Git; never relax the label |
| `kubectl` warnings about version skew | client 1.31 | upgrade to ≥ 1.34 |

## 10. Teardown (owner decides when)

**Order matters:** remove the namespace first, then ESO. Doing it the other way leaves the namespace stuck in `Terminating`, as happened on 12-08.
```bash
cd "$R"
$K -n argocd delete application posturesec --wait=true --timeout=300s
$K delete ns posturesec --wait=true --timeout=300s
$K -n argocd delete application external-secrets --wait=true --timeout=300s
$K get pv; $K get svc -A | grep LoadBalancer                 # nothing
cd "$R/terraform"
T=""; for a in aws_eks_addon.ebs_csi aws_guardduty_detector.this aws_iam_role.ebs_csi aws_iam_role.eso_reader \
  aws_iam_role_policy.eso_reader aws_iam_role_policy_attachment.ebs_csi aws_kms_alias.ebs aws_kms_alias.secrets \
  aws_kms_key.ebs aws_kms_key.secrets aws_kms_key_policy.ebs aws_kms_key_policy.secrets \
  aws_secretsmanager_secret.runtime module.eks module.vpc; do T="$T -target=$a"; done
terraform plan -destroy -input=false -no-color -var allow_root_caller=true $T -out=e2e-teardown.tfplan | grep '^Plan:'
sha256sum e2e-teardown.tfplan
```
**Expect:** `Plan: 0 to add, 0 to change, 83 to destroy.`

The **CloudTrail chain is kept**. Removing it turns off the audit log and needs a separate owner decision.

After owner approval:
```bash
cd "$R/terraform"
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ] \
  && sha256sum -c <<< "<sha> *e2e-teardown.tfplan" \
  && terraform apply -input=false -no-color e2e-teardown.tfplan > e2e-teardown.log 2>&1; tail -3 e2e-teardown.log
```
Then run the checks in `inc-007-eks-redeployment-manual-validation.md` §8.4.

The secret names are blocked for **7 days** after this teardown. Plan the next run for after that.

---

## Appendix A: what changed since the handover report

The handover report (evidence as of 12-08 15:19 UTC) is out of date in the following places:

| Handover says | Now |
|---|---|
| Stage 2: `git worktree add -b warroom/inc-007-…` | The branch exists; that command fails. Use the existing worktree (step 1) |
| Teaching stages 6–9 (deploy, verify, troubleshoot, roll back) | **Empty in the report.** Steps 7–10 here |
| No `terraform plan` / `apply` step in the walkthrough | Step 4 |
| EKS 1.32, ≈ $6/day | 1.35 (`4f43a57`); 1.32 is in extended support, ≈ $18.5/day |
| Gates red: 39 Checkov, 4 gitleaks | All gates green and enforced; 4 Checkov exceptions (E-1..E-4) and 5 gitleaks fingerprints, owner-approved |
| Checkov command with `--skip-check CKV_AWS_39,CKV_AWS_58` | No CLI skips; inline `#checkov:skip` with owner-approved reasons |
| Images by tag `:73922b0` | Pinned by digest (`095fef1`) |
| Backend gets `DB_*` as environment variables | Backend mounts `backend.env` from `posturesec-db-secret` as `/app/.env`; Postgres reads `*_FILE` |
| Argo CD follows the INC-007 branch | Follows `dev` (`8e5efac`). Hence the 7A/7B choice in step 7 |
| Namespace without Pod Security labels | `enforce/warn/audit=restricted` |
| Secret names blocked until 2026-12-10 | Blocked until **2026-12-15 21:17 UTC** (second teardown 12-08) |
| Teardown: ESO app, then namespace | Namespace first, then ESO (step 10) |
| `PYTHON=python bash tests/secrets/kind_eso_smoke.sh` → ALL PASS | Broken by the 12-08 hardening: it expected exactly 3 secret keys (now 4 with `backend.env`), and it replaced all DB volumes, dropping `db-credentials`, `run` and `tmp`. Fixed 2026-12-15; checked offline; **full run pending** (step 3) |
| `inc007_irsa_test.sh` | Its test pod lacked `seccompProfile` and `capabilities.drop`, which the `restricted` namespace requires, so it would be rejected. Fixed 2026-12-15; **not yet run against a cluster** |

## Appendix B: what is still not proven

| Item | Status |
|---|---|
| Full deployment of the hardened manifests on EKS (steps 7–8) | NOT RUN |
| Old `73922b0` images under the hardened security context | NOT RUN (7A risk) |
| New images from the INC-007 Dockerfiles in GHCR | NOT RUN: needs PR #65 merged |
| Write path (8.3) and browser test (8.5) on EKS | NOT RUN |
| NetworkPolicy enforcement on EKS | Known gap: vpc-cni network policy agent is off |
| Fixed `kind_eso_smoke.sh` and `inc007_irsa_test.sh` | Checked offline only; full run pending |
