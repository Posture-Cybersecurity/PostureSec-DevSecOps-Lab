# INC-007 Operator Runbook — Secrets Manager + EKS lab deployment

| | |
|---|---|
| Account / region | `955685857950` / `us-east-1` (IAM is global) |
| Branch | `warroom/inc-007-secrets-manager-eks-integration` (draft PR #65 → `dev`; **do not merge**) |
| Worktree | `C:\Users\user\Documents\Organization\POSTURE\DevSecOps-Training\STUDENT-WORK\PostureSec-inc007-secrets-wt` |
| Window covered | 2026-12-02 16:35 UTC → 2026-12-03 10:20 UTC, the documentation audit on 2026-12-03, and the Phase A teardown 2026-12-03 12:57–13:21 UTC |
| State | **Torn down 2026-12-03 (Phase A, owner-approved; §16, main doc §12).** The CloudTrail chain, the state backend and the IAM admin path remain (≈ $3.5–3.7/month). Phase B is not done. Not production-ready. |

This is the **canonical** handover for the INC-007 Secrets Manager + EKS workstream. It was rebuilt
on 2026-12-03 by comparing every shell command in the session's execution history
(718 recorded tool commands; 250 in this workstream) with the earlier runbook. §17 lists what was
added, which inconsistencies were found, and what is deliberately left out.

Related documents (no duplicates — each has one job):

| Document | Holds |
|---|---|
| `docs/warroom/INC-007-SECRETS-MANAGER-EKS.md` | Design, the Terraform change list, the plan and cost review (§10), deployment results and the 14-item E2E table (§11), findings (§11.4), owner actions (§11.5) |
| `docs/warroom/INC-007-MANUAL-RESOURCE-INVENTORY.md` | AWS resources outside Terraform state, with creator, method and recommended action |
| `docs/warroom/INC-007-REMEDIATION.md` (branch `warroom/inc-007-green-pipeline`, preserved at `896e791`) | The earlier INC-007 "green pipeline" workstream and how to reproduce its CI checks locally. This runbook does not repeat it. |
| `docs/warroom/evidence/inc-007-*` | Plans, checksums, address lists and apply logs (listed in §4) |

---

## 0. Conventions

| Field | Values |
|---|---|
| **Status** | `EXECUTED <time UTC>`: ran during the workstream; the output was checked · `OWNER-EXECUTED`: the owner ran it · `OWNER`: only the owner may run it (it needs MFA codes, a GitHub token or an owner decision) · `FUTURE`: documented, never run · `NOT AUTHORISED`: needs a separate authorisation · `NOT EXECUTED — DESTRUCTIVE`: cleanup, never run |
| **Actor** | `agent` = the Claude Code session, acting under the owner's written authorisations of 2026-12-02 · `owner` = the account owner, in their own terminal |
| **Evidence labels** | `MEASURED` = read back from AWS, Kubernetes or GitHub · `TESTED` = a positive and a negative case were both exercised · `STATIC_INSPECTION` = read from code or config · `INFERRED` = reasoned from evidence and documentation · `UNVERIFIED` = not checked |
| **Placeholders** | Values in `<…>` are typed at a hidden prompt or chosen by the operator. **No secret, token, password, key or kubeconfig credential appears anywhere in this document.** |

**Shells.** The agent ran engineering steps in **Git Bash** on Windows 11; those blocks are reproduced
as executed. Owner steps and the routine checks in §7.7 are also given in **Windows PowerShell 5.1**.
PowerShell blocks marked *equivalent* were written for this runbook; the Git Bash form is the one that ran.

---

## 1. Prerequisites

### 1.1 Tools (versions measured on the operator host, 2026-12-03)

| Tool | Version | Used for |
|---|---|---|
| Terraform | 1.11.3 (provider `hashicorp/aws` 5.100.0, locked in `terraform/.terraform.lock.hcl`) | §4 |
| AWS CLI | 2.42.1 | every AWS step |
| kubectl | 1.31.0 client (cluster 1.32; within the supported ±1 skew) | §7–§9 |
| Python | 3.11.9, with PyYAML | secret scripts, review scripts, test scripts |
| Checkov | 3.4.5 (`python -m checkov.main`, because `checkov` is not on PATH) **and** Docker image `bridgecrew/checkov:3.3.29` (the CI version) | §4.1 |
| Docker | 29.8.1 | gitleaks `ghcr.io/gitleaks/gitleaks:v8.30.1`, the Checkov image, the kind smoke test |
| GitHub CLI `gh` | 2.93.0, authenticated with an account that can read Actions runs and open PRs on `Posture-Cybersecurity/PostureSec-DevSecOps-Lab` | §10 |
| git | 2.49.0 | §2, §11 |
| kind 0.33.0, helm 3.17.1 | only for the local ESO smoke test (§2.2) | |
| curl | the Git-for-Windows build | §5.5. Microsoft-Store Python's `urllib` fails TLS verification to `api.github.com` on this host. |

### 1.2 Find the right repository and worktree

Every INC-007 command runs in the **secrets worktree**. The main checkout is on another branch
(`demo/dso-704`) and does **not** contain `deploy/secrets/`, `deploy/iam/` or the INC-007 Terraform.
Running an INC-007 script from there fails with "file not found". That is the likely cause of the
owner's first `put-ghcr-pull-secret.ps1` attempt on 2026-12-03, which exited with code 1 (§17.3).

```powershell
Set-Location C:\Users\user\Documents\Organization\POSTURE\DevSecOps-Training\STUDENT-WORK\PostureSec-inc007-secrets-wt
git worktree list
git branch --show-current          # must print: warroom/inc-007-secrets-manager-eks-integration
git status -sb                     # must show no unexpected changes; '## …...origin/…' tracking
git log --oneline -1               # the latest INC-007 commit (see §11.2)
git remote get-url origin          # https://github.com/Posture-Cybersecurity/PostureSec-DevSecOps-Lab.git
```

| Worktree (under `STUDENT-WORK\`) | Branch | Role in INC-007 |
|---|---|---|
| `PostureSec-inc007-secrets-wt` | `warroom/inc-007-secrets-manager-eks-integration` | **This workstream. Run everything here.** |
| `PostureSec-inc007-wt` | `warroom/inc-007-green-pipeline` @ `896e791` | Original INC-007 branch. **Preserve it; do not commit to it.** |
| `PostureSec-DevSecOps-Lab` | `demo/dso-704` (main checkout) | Not used. Its untracked `terraform.tfstate` is unrelated; INC-007 state lives in S3. |
| `PostureSec-DevSecOps-Lab-inc005`, `-inc006-wt`, `-sprint6-wt`, `-sprint7-wt`, `warroom-w3-wt` | other work | Not used. Do not modify. |

To recreate the worktree on another machine (FUTURE):

```bash
git clone https://github.com/Posture-Cybersecurity/PostureSec-DevSecOps-Lab.git && cd PostureSec-DevSecOps-Lab
git fetch origin warroom/inc-007-secrets-manager-eks-integration
git switch warroom/inc-007-secrets-manager-eks-integration
```

### 1.3 Shell environment

```bash
# Git Bash — set in every engineering shell (not repeated in the blocks below)
cd "/c/Users/user/Documents/Organization/POSTURE/DevSecOps-Training/STUDENT-WORK/PostureSec-inc007-secrets-wt"
export AWS_PROFILE=posturesec-deployer AWS_REGION=us-east-1 AWS_PAGER="" MSYS_NO_PATHCONV=1
K="kubectl --context inc007-posturesec-eks"
# MSYS_NO_PATHCONV=1 stops Git Bash rewriting "/aws/eks/..." and "file://..." arguments into Windows paths.
```

```powershell
# Windows PowerShell 5.1
Set-Location C:\Users\user\Documents\Organization\POSTURE\DevSecOps-Training\STUDENT-WORK\PostureSec-inc007-secrets-wt
$env:AWS_PROFILE = 'posturesec-deployer'; $env:AWS_REGION = 'us-east-1'; $env:AWS_PAGER = ''
```

### 1.4 Identities and permissions

| Name | What it is | Used for | Status |
|---|---|---|---|
| `posturesec-deployer` (CLI profile) | **Account root access key.** Used under the owner's lab exception of 2026-12-02; root MFA is deferred. | Every AWS step, and cluster admin through the EKS access entry `root` | In use. To be removed after §3.4. |
| `posturesec-admin` (IAM user) | Member of `posturesec-admins` (AdministratorAccess; every action is denied without MFA) | The intended human admin path | Has no MFA device and no access key yet (MEASURED). See §3.4. |
| `posturesec-tf` / `posturesec-tf-cached` (profiles) | Role `posturesec-tf-deployer-lab`. The trust allows only `posturesec-admin` with MFA under 1 h old; the role has a scoped inline policy and the `posturesec-deployer-boundary`. | The intended Terraform identity | Not usable until §3.4 is done. |
| EKS access entries | `root` and the deployer role (cluster admin); the node role and the EKS service role (EKS-managed) | kubectl | `root` exists only because of `allow_root_caller=true`. A deployer plan without it removes the entry. |
| IRSA `posturesec-eks-eso-reader` | Assumed only by SA `posturesec/posturesec-secrets-reader` with audience `sts.amazonaws.com` | ESO reads `posture/dev/{database,ghcr}` | Live (TESTED §9.1–9.2) |
| GitHub | The owner's account (org `Posture-Cybersecurity` admin). `gh` is used for runs and PRs. CI publishes images with its own `GITHUB_TOKEN`. | §10 | — |
| GHCR pull credential | Classic PAT stored in `posture/dev/ghcr` and synced to `posturesec/ghcr-secret` | Image pulls | Live. Its scope is under owner review (§5.5). |

### 1.5 Identity guard — run immediately before every AWS write

```bash
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ] || { echo "WRONG ACCOUNT - stop"; exit 1; }
aws sts get-caller-identity --query '[Account,Arn]' --output text   # expect: 955685857950  arn:aws:iam::955685857950:root
aws configure get region                                             # expect: us-east-1
```

```powershell
$acct = aws sts get-caller-identity --query Account --output text
if ($acct -ne '955685857950') { throw "Wrong account $acct - stop" }
aws sts get-caller-identity --query '[Account,Arn]' --output text
```

Once §3.4 is done, the expected ARN becomes `arn:aws:sts::955685857950:assumed-role/posturesec-tf-deployer-lab/terraform`. For any other account or region, **stop**.

### 1.6 Never do these

- Never put a secret value on a command line, in a Terraform file or tfvars, in a Git-tracked file, in CI logs or in documentation. Never print a value, or its length, hash, prefix or any encoded form (base64 counts).
- Never `kubectl get secret … -o yaml/json` without a filter, and never `base64 -d` a Secret to the terminal. Use the field-name-only recipes in §8.
- Never apply a plan whose sha256 differs from the reviewed checksum. Never apply a plan made before a code change.
- Never change the account, region or backend. Never run `terraform` with `-lock=false` for a write.
- Never merge PR #65, push to `dev`, change branch protection, rewrite history or force-push.
- Never weaken or remove the deployer role's MFA trust condition, a permissions boundary, CloudTrail or GuardDuty, or a CI gate. Never suppress a scanner finding without an owner-reviewed exception.
- Never use the token that was exposed earlier in the incident.
- Never run a §16 cleanup step without the owner's explicit instruction.

---

## Execution record (chronological index)

| # | Time (UTC) | Step | Actor | Status | Section |
|---|---|---|---|---|---|
| 1 | 12-02 16:35 | Verify `origin/warroom/inc-007-green-pipeline` = `896e791`; create the secrets worktree | agent | EXECUTED | §2.1 |
| 2 | 16:38–16:52 | Terraform secrets/ESO/IRSA code; Checkov; move compose and the 3 working files off the leaked DB password | agent | EXECUTED | §2.2, main doc §2 |
| 3 | 16:46–17:03 | Local kind + ESO smoke test | agent | EXECUTED | §2.2 |
| 4 | 17:05–17:11 | Push the branch (`bb654c9`); CI run 46931441109 (gates fail closed) | agent | EXECUTED | §10 |
| 5 | 17:19–17:27 | Read-only live-environment reconciliation (no cluster existed) | agent | EXECUTED | main doc §8 |
| 6 | 17:34–17:51 | Account migration: IAM admin path, deployer trust/policy, CLI profiles | agent | EXECUTED | §3.1–3.3 |
| 7 | 17:56–17:58 | Root bootstrap check; MFA bootstrap script prepared | agent | EXECUTED (the script itself: OWNER, not run) | §3.4 |
| 8 | 18:02–18:09 | Original review plan: **71 add / 0 / 0**; cost | agent | EXECUTED | §4.2 |
| 9 | 18:18–18:23 | Permissions boundaries; fmt/validate/Checkov gates | agent | EXECUTED | §3.5, §4.1 |
| 10 | 18:25–18:27 | Reviewed plan 1 (**94 add**), evidence, commit `3c29073`, apply 1 → **partial failure** | agent | EXECUTED | §4.3–4.4 |
| 11 | 18:28–18:45 | Argo `targetRevision`; app images moved to `:73922b0`; secret scripts | agent | EXECUTED | §7.2, §5 |
| 12 | 18:33–18:39 | Diagnosis, fix, reviewed plan 2 (**19 add**), apply 2 | agent | EXECUTED | §4.5–4.7 |
| 13 | 18:45 | DB secret value generated and stored | agent | EXECUTED | §5.2 |
| 14 | 18:52–19:00 | kubeconfig; infrastructure verification; drift plan exit 0 | agent | EXECUTED | §6, §4.8 |
| 15 | 19:01 | Commit and push `5b1d1dc` | agent | EXECUTED | §11 |
| 16 | 19:02–19:05 | Argo CD, ESO and the posturesec Application installed | agent | EXECUTED | §7.3–7.5 |
| 17 | 19:07–19:20 | IRSA, trust, DB-auth and credential-absence tests | agent | EXECUTED | §9.1–9.4 |
| 18 | 19:22–19:26 | Draft PR #65; PR run 46951163754 | agent | EXECUTED | §10 |
| 19 | 19:23–19:30 | Manual-resource inventory; prices; docs commit `c4ccdc9` | agent | EXECUTED | §12 |
| 20 | 12-03 ~10:0x | First GHCR script attempt (exit code 1) | owner | OWNER-EXECUTED (failed) | §5.4, §17.3 |
| 21 | 12-03 10:06:50 | GHCR token stored in `posture/dev/ghcr` | owner | OWNER-EXECUTED | §5.4 |
| 22 | 10:08–10:13 | ESO force-sync; pull recovery; app path; logs; digests; token-scope check | agent | EXECUTED | §8, §9.5–9.6, §5.5 |
| 23 | 10:15–10:16 | Docs commits `a52ea81`, `75c2915` | agent | EXECUTED | §11 |
| 24 | 12-03 (audit) | GHCR scope investigation (read-only); docs and test scripts rebuilt | agent | EXECUTED | §5.5, §17 |
| 25 | 12-03 12:57–12:58 | A1: delete Argo Applications `posturesec`, `external-secrets` | agent | EXECUTED (owner-approved) | §16.1 |
| 26 | 12:58–13:00 | Pre-checks; fresh re-plan identical to the approved 83-destroy plan | agent | EXECUTED | §16.2 |
| 27 | 13:01–13:13 | A2: apply the saved Phase A destroy plan (83 destroyed) | agent | EXECUTED (owner-approved) | §16.2 |
| 28 | 13:13–13:19 | Verification of destroyed and retained resources | agent | EXECUTED | §16.3 |
| 29 | 13:20 | A3: delete DB volume `vol-0fe3e549108fc0653` | agent | EXECUTED (owner-approved) | §16.4 |

---

## 2. Branch, worktree and pre-deployment validation

### 2.1 Create the worktree — `EXECUTED 2026-12-02 16:35` · agent
Where: the main checkout (only the `git worktree add` runs there) · Needs: git, a fetched `origin`.

```bash
cd "/c/Users/user/Documents/Organization/POSTURE/DevSecOps-Training/STUDENT-WORK/PostureSec-DevSecOps-Lab"
git fetch origin
git rev-parse origin/warroom/inc-007-green-pipeline        # expect 896e7912c9a8a6c0d7c737b912bc70d84b551f72
git worktree add -b warroom/inc-007-secrets-manager-eks-integration ../PostureSec-inc007-secrets-wt 896e7912c9a8a6c0d7c737b912bc70d84b551f72
```
Verify: `git worktree list` shows the new path on the new branch at `896e791`.
Failure: "branch already exists" means it was created before. Use `git worktree list`, and **never** `-B` (that would reset the branch).

### 2.2 Code-level validation before any AWS write — `EXECUTED 16:38–17:03` · agent

```bash
terraform -chdir=terraform fmt -recursive
terraform -chdir=terraform init -backend=false -input=false && terraform -chdir=terraform validate
docker run --rm -v "$PWD/terraform:/tf" bridgecrew/checkov:3.3.29 -d /tf --framework terraform --skip-check CKV_AWS_39,CKV_AWS_58 --compact --quiet
helm repo update                                    # chart caches for the smoke test
PYTHON=python bash tests/secrets/kind_eso_smoke.sh  # kind v1.37 node + ESO 2.15.0, fake provider
docker compose config -q                            # must FAIL without .env (POSTGRES_PASSWORD is required)
for p in terraform/secrets.tf terraform/outputs.tf k8s argocd docs/warroom/INC-007-SECRETS-MANAGER-EKS.md tests/secrets docker-compose.yml .env.example; do
  echo "$p: $(docker run --rm -v "$PWD:/repo" ghcr.io/gitleaks/gitleaks:v8.30.1 dir "/repo/$p" --config /repo/.gitleaks.toml --redact --no-banner --exit-code 1 2>&1 | grep -E 'leaks found|no leaks')"; done
```
Expected:
- The smoke test prints **ALL PASS** and exits 0. Its five checks are listed in main doc §6. It deletes its kind cluster at the end; check with `kind get clusters`, which should not list it.
- `docker compose config` refuses to run without `.env`.
- gitleaks reports `no leaks found` for every changed file.

Recovery: if the smoke test is interrupted, run `kind delete cluster --name <name printed by the script>`.

### 2.3 Remove the leaked DB password from working files — `EXECUTED 16:52` · agent
The old password was found in `README.md`, `backend/.env.example` and `deploy/setup.sh` by a comparison that printed nothing. It was replaced with a placeholder, an empty value and a required environment variable respectively. The method is described in main doc §2, line "README.md…".

The value still appears **by design** in four sprint-7 teaching documents. That is the owner decision behind the 4 known gitleaks findings (§14).

---

## 3. IAM (account `955685857950`)

### 3.1 Admin group/user, deployer trust and inline policy — `EXECUTED 2026-12-02 17:43` · agent
Identity: root · Needs: `iam:CreateGroup/CreateUser/AttachGroupPolicy/PutGroupPolicy/AddUserToGroup/PutRolePolicy/UpdateAssumeRolePolicy`, `access-analyzer:ValidatePolicy`.

```bash
for f in deployer-policy admin-force-mfa-policy; do
  aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY --policy-document "file://deploy/iam/$f.json" --query 'findings[].[findingType,issueCode]' --output text; done
aws accessanalyzer validate-policy --policy-type RESOURCE_POLICY --validate-policy-resource-type AWS::IAM::AssumeRolePolicyDocument \
  --policy-document file://deploy/iam/deployer-trust-policy.json --query 'findings[].[findingType,issueCode]' --output text
set -e
aws iam create-group --group-name posturesec-admins --query Group.Arn --output text
aws iam attach-group-policy --group-name posturesec-admins --policy-arn arn:aws:iam::aws:policy/AdministratorAccess
aws iam put-group-policy --group-name posturesec-admins --policy-name require-mfa --policy-document file://deploy/iam/admin-force-mfa-policy.json
aws iam create-user --user-name posturesec-admin --tags Key=Project,Value=PostureSec Key=Purpose,Value=admin-replaces-root-keys --query User.Arn --output text
aws iam add-user-to-group --group-name posturesec-admins --user-name posturesec-admin
aws iam put-role-policy --role-name posturesec-tf-deployer-lab --policy-name posturesec-tf-deployer-lab-scoped --policy-document file://deploy/iam/deployer-policy.json
aws iam update-assume-role-policy --role-name posturesec-tf-deployer-lab --policy-document file://deploy/iam/deployer-trust-policy.json
```
Expected: Access Analyzer reports no `ERROR` or `SECURITY_WARNING` findings, and the group and user ARNs are printed.
Verify: `aws iam get-role --role-name posturesec-tf-deployer-lab --query Role.AssumeRolePolicyDocument` shows only `user/posturesec-admin`, with `aws:MultiFactorAuthPresent` and `MultiFactorAuthAge ≤ 3600`.
Failure: `EntityAlreadyExists` means the step was already done. Verify and continue; do not delete and recreate.
**Must not:** loosen the trust policy, or attach AdministratorAccess to the deployer role.

### 3.2 Deny deployer self-modification — `EXECUTED 17:45` · agent

```bash
aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY --policy-document file://deploy/iam/deployer-policy.json --query 'length(findings)' --output text
aws iam put-role-policy --role-name posturesec-tf-deployer-lab --policy-name posturesec-tf-deployer-lab-scoped --policy-document file://deploy/iam/deployer-policy.json
aws iam simulate-principal-policy --policy-source-arn arn:aws:iam::955685857950:role/posturesec-tf-deployer-lab \
  --action-names iam:PutRolePolicy --resource-arns arn:aws:iam::955685857950:role/posturesec-tf-deployer-lab \
  --query 'EvaluationResults[0].EvalDecision' --output text
```
Expected: `0` findings, then `explicitDeny`. The `DenySelfModification` statement is part of the committed `deploy/iam/deployer-policy.json`.

### 3.3 CLI profiles for the non-root path — `EXECUTED 17:49` · agent (contains no secrets)

```bash
cp ~/.aws/config ~/.aws/config.bak-inc007-20261202
cat >> ~/.aws/config <<'EOF'

[profile posturesec-admin]
region = us-east-1

[profile posturesec-tf]
role_arn = arn:aws:iam::955685857950:role/posturesec-tf-deployer-lab
source_profile = posturesec-admin
mfa_serial = arn:aws:iam::955685857950:mfa/posturesec-admin
role_session_name = terraform
duration_seconds = 3600
region = us-east-1

[profile posturesec-tf-cached]
credential_process = aws configure export-credentials --profile posturesec-tf --format process
region = us-east-1
EOF
```
Verify: `grep -n "posturesec-tf\|posturesec-admin" ~/.aws/config` shows the three stanzas. `posturesec-tf-cached` fails closed until a cached `posturesec-tf` session exists (Terraform cannot prompt for MFA).

### 3.4 Admin MFA and access-key bootstrap — `OWNER` (not run; on 2026-12-02 there was no MFA device and no access key, MEASURED)

```powershell
Set-Location C:\Users\user\Documents\Organization\POSTURE\DevSecOps-Training\STUDENT-WORK\PostureSec-inc007-secrets-wt
powershell -ExecutionPolicy Bypass -File deploy\iam\bootstrap-admin-mfa.ps1
```
The script:
- prompts for two consecutive TOTP codes;
- creates the virtual MFA device and the admin access key, and stores the key in profile `posturesec-admin` without printing it;
- tests the role assumption.

Expected last line: `OK: arn:aws:sts::955685857950:assumed-role/posturesec-tf-deployer-lab/terraform`.

Then, as the owner:
1. `aws sts get-caller-identity --profile posturesec-tf` (prompts for MFA and caches the session).
2. Re-plan with `AWS_PROFILE=posturesec-tf-cached` and **without** `-var allow_root_caller=true` (§4). That plan removes the `root` EKS access entry; review it like any plan.
3. Delete the root access keys and enable root MFA in the console.

Failure: "MFA code already used" means wait for the next 30-second window. If the role assumption is denied, compare the trust policy with `deploy/iam/deployer-trust-policy.json`.

### 3.5 Permissions boundaries — `EXECUTED 18:21–18:23` · agent

```bash
for f in workload-boundary deployer-boundary deployer-policy; do
  aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY --policy-document file://deploy/iam/$f.json --query 'findings[].[findingType,issueCode]' --output text; done
for n in workload deployer; do
  aws iam create-policy --policy-name posturesec-$n-boundary --description "INC-007 permissions boundary ($n), managed in deploy/iam" \
    --policy-document file://deploy/iam/$n-boundary.json --tags Key=Project,Value=PostureSec Key=ManagedBy,Value=deploy-iam --query Policy.Arn --output text; done
aws iam put-role-permissions-boundary --role-name posturesec-tf-deployer-lab --permissions-boundary arn:aws:iam::955685857950:policy/posturesec-deployer-boundary
aws iam put-role-policy --role-name posturesec-tf-deployer-lab --policy-name posturesec-tf-deployer-lab-scoped --policy-document file://deploy/iam/deployer-policy.json
R=arn:aws:iam::955685857950:role/posturesec-tf-deployer-lab
sim() { aws iam simulate-principal-policy --policy-source-arn $R --action-names $1 --resource-arns $2 ${3:+--context-entries ContextKeyName=iam:PermissionsBoundary,ContextKeyValues=$3,ContextKeyType=string} --query 'EvaluationResults[0].EvalDecision' --output text; }
sim iam:CreateRole arn:aws:iam::955685857950:role/posturesec-x
sim iam:CreateRole arn:aws:iam::955685857950:role/posturesec-x arn:aws:iam::955685857950:policy/posturesec-workload-boundary
```

| Simulation on the deployer role | Measured |
|---|---|
| `iam:CreateRole` without a boundary | `explicitDeny` |
| `iam:CreateRole` with `iam:PermissionsBoundary=…/posturesec-workload-boundary` | `allowed` |
| `iam:CreatePolicyVersion` on the workload boundary; `iam:DeleteRolePermissionsBoundary` | `explicitDeny` |
| `secretsmanager:GetSecretValue` | `explicitDeny` |
| `eks:CreateCluster`, `cloudtrail:CreateTrail`, `guardduty:CreateDetector` | `allowed` |

The boundaries are intentionally outside Terraform: the deployer must not be able to widen its own ceiling. Change them only through `deploy/iam/` and review.

---

## 4. Terraform

Working directory `terraform/` in the worktree. Backend: `s3://posturesec-tfstate-955685857950/eks/terraform.tfstate`, with a native S3 lockfile (`use_lockfile = true`).
- `allowed_account_ids = ["955685857950"]`, region `us-east-1`.
- A provider-level postcondition refuses any caller except the deployer role, unless `-var allow_root_caller=true` (the owner's lab exception) is set.
- The DynamoDB table `posturesec-tf-lock` is **not** used by this branch; other branches still use it.

Evidence files (all in `docs/warroom/evidence/`):

| File set | Content | sha256 of the `.tfplan` |
|---|---|---|
| `inc-007-terraform-plan-2026-12-02.{txt,addresses.txt}` | Original review plan, 71 add | n/a (plan file not kept: it was made in a scratch copy) |
| `inc-007-apply-plan-2026-12-02.{tfplan,txt,addresses.txt,sha256}` | Reviewed plan 1, 94 add | `68d440ff448a0a5057236d70a36c695ea3ffeaa8e6d73b62b570d57b4d646b23` |
| `inc-007-apply-2026-12-02.log` | Apply 1 (partial failure) | — |
| `inc-007-apply-plan-2026-12-02-resume.{tfplan,txt,addresses.txt,sha256}` | Reviewed plan 2, 19 add | `7911ffeac16fa52b1fce328ac5a595f8880fa91bcb70b4d65f0c771503db38d8` |
| `inc-007-apply-2026-12-02-resume.log` | Apply 2, `APPLY EXIT 0` | — |

Verify an evidence checksum (PowerShell): `Get-FileHash docs\warroom\evidence\inc-007-apply-plan-2026-12-02-resume.tfplan -Algorithm SHA256`.

### 4.0 Backend pre-check — `EXECUTED 18:02` · agent (read-only)

```bash
aws s3api list-objects-v2 --bucket posturesec-tfstate-955685857950 --query 'Contents[].[Key,Size,LastModified]' --output text
aws s3api get-bucket-versioning --bucket posturesec-tfstate-955685857950 --query Status --output text      # Enabled
aws s3api get-public-access-block --bucket posturesec-tfstate-955685857950 --query PublicAccessBlockConfiguration --output text
aws eks list-clusters --query clusters --output text                                                     # empty before the first apply
```

### 4.1 Gates — `EXECUTED` before every plan · agent

```bash
terraform -chdir=terraform fmt -check -recursive && echo fmt-ok
terraform -chdir=terraform init -reconfigure -input=false -no-color
terraform -chdir=terraform validate -no-color
docker run --rm -v "$PWD/terraform:/tf" bridgecrew/checkov:3.3.29 -d /tf --framework terraform --skip-check CKV_AWS_39,CKV_AWS_58 --compact --quiet   # CI parity (18:23)
python -m checkov.main -d terraform --framework terraform --skip-check CKV_AWS_39,CKV_AWS_58 --compact --quiet                                      # local 3.4.5 (18:37)
```
Expected: fmt and validate are clean; Checkov reports `Passed 132, Failed 8`. The 8 findings are listed in main doc §11.4; none is suppressed. The two skips are the CI baseline.
Failure: `checkov: command not found` means use `python -m checkov.main`. If init asks to migrate state, **stop**: the backend config has changed.

### 4.2 Original review plan — `EXECUTED 18:03–18:09` · agent (no lock write)
This was made in a **scratch copy** of `terraform/` with the root-caller guard removed (before `allow_root_caller` existed), with `-lock=false`, so nothing was written to the backend.

```bash
S=<scratch-dir>; rm -rf "$S" && mkdir -p "$S" && cp terraform/*.tf terraform/terraform.tfvars "$S"/
# (the data "aws_caller_identity" postcondition block was replaced with an empty data block in $S/secrets.tf)
cd "$S" && terraform init -reconfigure -input=false -no-color
terraform plan -lock=false -input=false -no-color -out=root.tfplan > plan.txt 2>&1
aws s3api list-objects-v2 --bucket posturesec-tfstate-955685857950 --query 'Contents[].[Key,Size,LastModified]' --output text   # unchanged
```
Result: `Plan: 71 to add, 0 to change, 0 to destroy`. The plan, its cost and its security review are in main doc §10. This plan was **not applied**.

### 4.3 Reviewed plan 1 — `EXECUTED 18:25–18:27` · agent

```bash
cd terraform
aws sts get-caller-identity --query '[Account,Arn]' --output text
terraform plan -input=false -no-color -var allow_root_caller=true -out=inc007.tfplan > ../../inc007-plan.txt 2>&1; echo "plan exit $?"
terraform show -json inc007.tfplan > ../../inc007-plan.json
# review: actions per resource (only "create" allowed), addresses compared with the original 71,
# EKS endpoint/CIDRs, launch-template block device KMS key, boundaries on every aws_iam_role
python - <<'EOF'
import json, collections
p = json.load(open("../../inc007-plan.json"))
rc = [r for r in p["resource_changes"] if r["mode"] == "managed"]
print(collections.Counter("/".join(r["change"]["actions"]) for r in rc))
print("non-create:", [r["address"] for r in rc if r["change"]["actions"] != ["create"]])
EOF
sha256sum inc007.tfplan
```
Save the evidence and commit the reviewed configuration **before** applying:

```bash
E=docs/warroom/evidence
mv ../inc007-plan.txt $E/inc-007-apply-plan-2026-12-02.txt && cp terraform/inc007.tfplan $E/inc-007-apply-plan-2026-12-02.tfplan
python -c "import json;p=json.load(open('<scratch>/inc007-plan.json'));rows=sorted((r['change']['actions'][0],r['address']) for r in p['resource_changes'] if r['mode']=='managed');open('$E/inc-007-apply-plan-2026-12-02.addresses.txt','w').write('\n'.join(f'{a:7} {b}' for a,b in rows)+'\n')"
(cd $E && sha256sum inc-007-apply-plan-2026-12-02.tfplan inc-007-apply-plan-2026-12-02.txt | tee inc-007-apply-plan-2026-12-02.sha256)
docker run --rm -v "$PWD:/repo" ghcr.io/gitleaks/gitleaks:v8.30.1 dir /repo/docs/warroom/evidence --config /repo/.gitleaks.toml --redact --no-banner
git add -A terraform deploy/iam docs/warroom/evidence && git commit -F <message-file>      # 3c29073
```
Expected: `Plan: 94 to add, 0 to change, 0 to destroy`, and no non-create action. Compared with the 71-resource plan, the additions are only the approved controls (CloudTrail and its bucket, GuardDuty, the EBS and logs CMKs, the launch template). gitleaks: `no leaks found`.
**Stop and report** if the plan contains any destroy, replace or update, an address outside the approved scope, or a different account or region.

### 4.4 Apply 1 — `EXECUTED 18:27` → **partial failure** · agent

```bash
cd terraform
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ] || { echo WRONG ACCOUNT; exit 1; }
sha256sum inc007.tfplan | grep -q '^68d440ff448a0a5057236d70a36c695ea3ffeaa8e6d73b62b570d57b4d646b23' || { echo CHECKSUM MISMATCH; exit 1; }
terraform apply -input=false -no-color inc007.tfplan > ../docs/warroom/evidence/inc-007-apply-2026-12-02.log 2>&1; echo "APPLY EXIT $?" >> ../docs/warroom/evidence/inc-007-apply-2026-12-02.log
```
Result: everything up to the EKS log group was created, then the apply stopped with `CreateLogGroup … InvalidParameterException: The specified KMS Key Id could not be found`. Nothing was destroyed or replaced.

### 4.5 Diagnosis and code fix — `EXECUTED 18:30–18:37` · agent

```bash
aws logs describe-log-groups --log-group-name-prefix /aws/eks/posturesec-eks --query 'logGroups[].[logGroupName,kmsKeyId]' --output text   # nothing created
aws kms describe-key --key-id <logs-key-arn> --query 'KeyMetadata.[KeyState,Enabled]' --output text                                        # Enabled
```
- **Root cause:** `aws_kms_key_policy.<x>.key_id` reads back as the bare key **id**, but CloudWatch Logs requires the key **ARN**.
- **Fix:** `local.logs_kms_key_arn` / `local.ebs_kms_key_arn` in `terraform/security.tf`, built from the key-policy resources so the ordering is kept. They feed `cloudwatch_log_group_kms_key_id` and the launch template's `kms_key_id`.
- **Second issue:** the re-plan showed 2 GuardDuty feature **replacements**, because AWS adds sub-features and the provider treats that as ForceNew. Modelling them failed: `expected name to be one of […], got RDS_DATA_RISK`. Fixed with `lifecycle { ignore_changes = [additional_configuration] }`. This is a documented shortcut.

### 4.6 Reviewed plan 2 (resume) — `EXECUTED 18:37–18:39` · agent

```bash
python -m checkov.main -d terraform --framework terraform --skip-check CKV_AWS_39,CKV_AWS_58 --compact --quiet > <scratch>/checkov-replan.txt 2>&1
cd terraform && aws sts get-caller-identity --query '[Account,Arn]' --output text
terraform plan -no-color -var allow_root_caller=true -out=inc007-replan.tfplan > <scratch>/replan.txt 2>&1
terraform show -json inc007-replan.tfplan > <scratch>/replan.json
python - <<'EOF'   # every change must be a "create" already present in reviewed plan 1
import json
p = json.load(open("<scratch>/replan.json"))
rev = {}
for l in open("../docs/warroom/evidence/inc-007-apply-plan-2026-12-02.addresses.txt"):
    l = l.strip()
    if l: a, addr = l.split(None, 1); rev[addr] = a
bad = [rc["address"] for rc in p["resource_changes"] if rc["change"]["actions"] not in (["no-op"], ["read"])
       and not (rc["change"]["actions"] == ["create"] and rev.get(rc["address"]) == "create")]
print("unexpected:", bad)
EOF
cp inc007-replan.tfplan ../docs/warroom/evidence/inc-007-apply-plan-2026-12-02-resume.tfplan
# + .txt (refresh lines removed), .addresses.txt, .sha256 as in §4.3
```
Expected and measured: `Plan: 19 to add, 0 to change, 0 to destroy`; `unexpected: []`; sha256 `7911ffea…d38d8`.
Failure: if the address file has CRLF line endings or "action address" pairs, strip and split it as shown. A naive set comparison reports false mismatches.

### 4.7 Apply 2 — `EXECUTED 18:39–18:57` · agent

```bash
cd terraform; L=../docs/warroom/evidence/inc-007-apply-2026-12-02-resume.log
{ echo "caller: $(aws sts get-caller-identity --query '[Account,Arn]' --output text)"
  [ "$(sha256sum inc007-replan.tfplan | cut -c1-64)" = 7911ffeac16fa52b1fce328ac5a595f8880fa91bcb70b4d65f0c771503db38d8 ] || { echo "CHECKSUM MISMATCH - not applying"; exit 1; }
  terraform apply -no-color -input=false inc007-replan.tfplan; echo "APPLY EXIT $?"; } > "$L" 2>&1
```
Expected and measured: `Apply complete! Resources: 19 added, 0 changed, 0 destroyed.`, then `APPLY EXIT 0`. The EKS cluster and node group take about 15 minutes.

### 4.8 Drift check — `EXECUTED 19:00` · agent

```bash
terraform -chdir=terraform plan -detailed-exitcode -var allow_root_caller=true -lock=false -no-color > /dev/null; echo "exit $?"   # 0 = no drift
terraform -chdir=terraform state list | wc -l                                                                                    # 122 (re-measured 2026-12-03)
```
`-lock=false` is acceptable here only because this is a read-only plan.

### 4.9 Plan-file hygiene — `EXECUTED 18:39` · agent
`git rm --cached terraform/inc007.tfplan`; `.gitignore` now contains `terraform/*.tfplan`. Working plan files stay local. Only the copies in `docs/warroom/evidence/` are committed, and they contain no secret values: the secret containers have no `secret_string`.

---

## 5. Secrets Manager

### 5.1 Secret containers — created by Terraform (apply 1) · agent
`posture/dev/database` and `posture/dev/ghcr` exist as containers only, encrypted with CMK `alias/posture/dev/secrets` and with a 7-day recovery window. Terraform references them by ARN only and never holds a value.

```bash
aws secretsmanager describe-secret --secret-id posture/dev/database --query '{versions:VersionIdsToStages,kms:KmsKeyId,changed:LastChangedDate}'
```

### 5.2 Database credential — `EXECUTED 2026-12-02 18:45` · agent
Identity: root. The deployer role is explicitly denied `PutSecretValue` by its boundary, because writing values is an admin act. Needs: `secretsmanager:DescribeSecret/PutSecretValue` and `kms:GenerateDataKey` on the secrets CMK.

```bash
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ] || exit 1
python deploy/secrets/put_database_secret.py --if-empty
aws secretsmanager describe-secret --secret-id posture/dev/database --query 'VersionIdsToStages'   # metadata only
ls "${TEMP:-/tmp}" | grep -c '^inc007-db-'                                                        # 0: temp file removed
```
How it works:
- generates `POSTGRES_PASSWORD` with `secrets.token_urlsafe(32)`;
- writes the JSON to a `mkstemp` file (mode 600) and passes it as `--secret-string file://<tmp>`;
- deletes the file.

`--if-empty` refuses to overwrite an existing value. Expected: `posture/dev/database: new version stored (AWSCURRENT); value not displayed.`

### 5.3 Database credential update — `FUTURE`, not tested · owner or engineer with admin rights
Postgres reads `POSTGRES_PASSWORD` only at `initdb`, so a new Secrets Manager value must also be set inside the running database. Otherwise the backend fails authentication after its next restart.

```bash
python deploy/secrets/put_database_secret.py                       # new version (no --if-empty)
$K -n posturesec annotate externalsecret posturesec-db-secret force-sync=$(date +%s) --overwrite
$K -n posturesec rollout restart deploy/posturesec-db && $K -n posturesec rollout status deploy/posturesec-db
$K -n posturesec exec deploy/posturesec-db -- sh -c 'psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "ALTER USER \"$POSTGRES_USER\" WITH PASSWORD '"'"'$POSTGRES_PASSWORD'"'"'"'
$K -n posturesec rollout restart deploy/posturesec-backend && $K -n posturesec rollout status deploy/posturesec-backend
```
Security considerations:
- The value is expanded by the **pod's** shell, never the operator's.
- It does, however, become part of `psql`'s argument list inside the DB container for the moment the command runs.
- If Postgres statement logging is ever enabled, `ALTER USER … PASSWORD` would be logged. Check `SHOW log_statement` (expect `none`) first.

Verify with the Service-path test in §9.3 and `GET /api/posts` in §9.5. Automated rotation remains a deferred finding (CKV2_AWS_57).

### 5.4 GHCR pull credential — `OWNER-EXECUTED 2026-12-03 10:06:50 UTC` · owner
Stored as version `919d7fb2-…` (`AWSCURRENT`).

Where: **PowerShell, in the secrets worktree.** Identity: root (later the admin). Needs `secretsmanager:PutSecretValue` on `posture/dev/ghcr`.

```powershell
Set-Location C:\Users\user\Documents\Organization\POSTURE\DevSecOps-Training\STUDENT-WORK\PostureSec-inc007-secrets-wt
Test-Path .\deploy\secrets\put-ghcr-pull-secret.ps1      # must be True; False means you are in the wrong checkout (§1.2)
powershell -ExecutionPolicy Bypass -File deploy\secrets\put-ghcr-pull-secret.ps1
kubectl --context inc007-posturesec-eks annotate externalsecret ghcr-secret -n posturesec force-sync=$(Get-Date -UFormat %s) --overwrite
```
Prompts:
1. `<GHCR_USERNAME>`, which is visible.
2. The token, read as a SecureString and never echoed.

How the script handles the token:
- writes `{username, token}` to a temp file that only the current user can read (`icacls`);
- calls `put-secret-value --secret-string file://<tmp>`;
- deletes the file and zeroes the in-memory copy.

Expected output:
- `AWSCURRENT`
- `posture/dev/ghcr updated (value not displayed). Force ESO to refresh:`

| Failure | Cause | Recovery |
|---|---|---|
| `…put-ghcr-pull-secret.ps1 cannot be found` / file not found | Run from the main checkout | `Set-Location` to the worktree (above) |
| `Profile posturesec-deployer is account …, expected 955685857950` | Wrong profile or credentials | Fix the profile and re-run. Nothing was written. |
| `put-secret-value failed` | IAM denied, or KMS key disabled | `aws secretsmanager describe-secret --secret-id posture/dev/ghcr`; check the identity (§1.5) |
| `kubectl annotate` fails with `context … not found` or `Unauthorized` | kubeconfig not set up, or the wrong profile | §7.1 |

Verify, without the value (agent, 10:08):

```bash
aws secretsmanager list-secret-version-ids --secret-id posture/dev/ghcr --query 'Versions[].{id:VersionId,stages:VersionStages,created:CreatedDate}'
```

Then run §8.2 and §9.5. **Must not:** paste the token into chat, a terminal argument, a file in the repo or a ticket.

### 5.5 GHCR credential scope investigation — `EXECUTED 2026-12-03` · agent (read-only, value never printed)
The owner stated that the token was provisioned with the minimum permissions intended for this deployment. This section records the evidence gathered to test that statement. **No credential was changed.**

**Method.**
- The token is read from the ESO-synced Secret in-process and written into a curl config file in the scratch directory (umask 077).
- Only GET requests are made. Only selected response headers and fields are printed.
- The file is deleted afterwards, and its deletion was verified with `ls … | grep -c gh-audit` = 0.

```bash
set -f; umask 077; C=<scratch>/gh-audit.cfg
$K -n posturesec get secret ghcr-secret -o jsonpath='{.data.\.dockerconfigjson}' | python -I -c "import sys,json,base64;e=json.loads(base64.b64decode(sys.stdin.read()))['auths']['ghcr.io'];print('header = \"Authorization: token '+e['password']+'\"')" > "$C"
curl -s -o /dev/null -D - -K "$C" https://api.github.com/user | grep -iE '^(HTTP/|x-oauth-scopes|github-authentication-token-expiration)'
curl -s -K "$C" https://api.github.com/user/memberships/orgs/Posture-Cybersecurity            # print .state/.role only
curl -s -K "$C" "https://api.github.com/orgs/Posture-Cybersecurity/packages/container/posturesec-devsecops-lab%2Fposturesec-backend"   # .visibility, .repository
curl -s -K "$C" https://api.github.com/repos/Posture-Cybersecurity/PostureSec-DevSecOps-Lab     # .private, .permissions
curl -s -K "$C" "https://api.github.com/user/repos?per_page=100&affiliation=owner,collaborator,organization_member"   # counts only
rm -f "$C"
python -X utf8 -I tests/secrets/inc007_credential_sweep.py --secret ghcr --extra-glob "C:/Users/user/.claude/projects/**/*.jsonl"
```

**Evidence.**

| # | Fact | Label |
|---|---|---|
| E1 | `X-OAuth-Scopes: repo, write:packages`; `github-authentication-token-expiration: 2026-12-28 10:32:04 UTC` | MEASURED |
| E2 | A scope header is returned, so the token is a **classic** PAT. GitHub Packages supports only classic PATs (GitHub Docs, *About permissions for GitHub Packages*). | MEASURED + documented |
| E3 | The token belongs to the owner's own GitHub account (the same as the stored username and the git user). Org `Posture-Cybersecurity` membership is `active`, role **`admin`**. | MEASURED |
| E4 | Packages `posturesec-devsecops-lab/posturesec-{backend,frontend}`: visibility **private**, linked to repository `Posture-Cybersecurity/PostureSec-DevSecOps-Lab`, which is **public** | MEASURED |
| E5 | On that repository the user holds `admin, maintain, push, triage, pull` | MEASURED |
| E6 | Repositories the token can reach: 62 (21 private). It can push to 56, is admin on 54, and can push to 15 private ones. | MEASURED |
| E7 | GitHub Docs (*Working with the Container registry*): `read:packages` is the scope "to download container images and read their metadata". `write:packages` downloads **and uploads**. | documented |
| E8 | GitHub Docs (same page): selecting `write:packages` in the classic-token UI **also selects `repo` by default**, and GitHub calls `repo` "unnecessary and broad access". The documented workaround is the URL `https://github.com/settings/tokens/new?scopes=write:packages`. | documented |
| E9 | GitHub Docs (*Scopes for OAuth apps*): `repo` "grants full access to public and private repositories", and also access to manage organisation-owned resources (projects, invitations, team memberships, webhooks). | documented |
| E10 | GitHub Docs (*Managing your personal access tokens*): a token has the owner's capabilities, "further limited by" its scopes. A scope never adds access the user lacks. | documented |
| E11 | The stored token appears in **none** of: Terraform state, git history, Kubernetes objects other than its Secret, app/ESO/Argo logs, CloudTrail, docs, temp files, any local Claude transcript, or the scratch directory. The ESO positive control MATCHes. The transcripts do contain 52 lines with classic-PAT-shaped strings, so the matcher would have found the earlier exposed token if it had been reused. | TESTED |
| E12 | The cluster's only use of the credential is `imagePullSecrets` (pull). CI publishes with its own `GITHUB_TOKEN` (`packages: write`, `build-push` job only). | STATIC_INSPECTION + MEASURED (§9.5) |
| E13 | A pull with a `read:packages`-only token was **not** tested, because no such token exists here. | UNVERIFIED |

**Scopes, package access and repository permissions are three separate things.**
- **Token scopes** (E1) are the ceiling on what the token may do *on the user's behalf*.
- **Package role** (Read / Write / Admin on the package) and **repository role** (E5, E6) are what the *user* is allowed to do.
- Effective access is what both allow (E10, INFERRED). The user is an org admin and a repository admin, so the scopes are the only limit. As stored, the credential can:
  - push and overwrite image tags in the org's GHCR namespace (`write:packages`), including the tags this cluster runs;
  - perform repository writes and admin-level API actions on 56 repositories, including 15 private ones, within branch-protection limits (`repo`);
  - manage org-owned resources such as webhooks and team memberships (INFERRED from E3, E9).

  It cannot delete packages: that needs `delete:packages`.

**Who can read the credential today.**
- AWS principals with `GetSecretValue` on `posture/dev/ghcr`: root and the admin user.
- The IRSA reader role, and therefore any pod that runs as SA `posturesec/posturesec-secrets-reader` (creating one needs pod-create rights in `posturesec`).
- Anyone with `get secret` in `posturesec` (cluster admins: `root` and the deployer access entries).
- The kubelets that pull the images.

**Conclusion (evidence-based).**
- The token works, is not the earlier exposed token (E11) and expires in 25 days.
- Measured against what this deployment needs, it is **not** minimum and **not** pull-only. GitHub's documented minimum for pulling is `read:packages` (E7). The stored token adds upload rights (`write:packages`) and full repository control (`repo`) (E1, E9). The owner's account is org and repository admin, so those extra scopes turn into real write and admin capabilities (E3, E5, E6).
- This conflicts with the INC-007 requirement that push and pull credentials stay separate.
- The pair `repo, write:packages` is exactly what GitHub's classic-token UI produces when `write:packages` is ticked (E8). That points to an accidental scope selection rather than a deliberate one. **This is INFERRED**: GitHub exposes no creation record through the token, so how the token was actually created cannot be established from the evidence available here.
- `read:packages` being sufficient is documented but not measured here (E13).

**Credential options. Not executed; owner decision. The current credential stays as it is.**

| Option | What | Effect | Trade-off |
|---|---|---|---|
| A | Classic PAT with only `read:packages`, created from `https://github.com/settings/tokens/new?scopes=read:packages`. Ideally owned by a bot or machine account that has only **Read** on the two packages. Store it with §5.4, re-check the scope with the `curl` line above (expect `X-OAuth-Scopes: read:packages`), then revoke the current token. | Meets pull-only. With a bot account, a leak can no longer reach the owner's admin rights. | Needs a new token and a short rotation, about 5 minutes. |
| B | Make the two packages public (the source repository is already public), and drop the pull secret. | No pull credential to protect at all. | Architecture and visibility decision for the owner; the images become world-readable. |
| C | Keep the current token under a recorded, owner-signed risk acceptance until it expires on 2026-12-28. | No work now. | The over-privilege remains; there is a second rotation date to track. |

---

## 6. Infrastructure verification — `EXECUTED 2026-12-02 18:52–19:00` · agent (all MEASURED)
Identity: root. Needs only read-only `eks:Describe*/List*`, `ec2:Describe*`, `iam:GetRole`, `logs:Describe*`, `cloudtrail:GetTrail*` and `guardduty:Get*/List*`.

```bash
aws eks describe-cluster --name posturesec-eks --query 'cluster.{status:status,version:version,priv:resourcesVpcConfig.endpointPrivateAccess,pub:resourcesVpcConfig.endpointPublicAccess,cidrs:resourcesVpcConfig.publicAccessCidrs,auth:accessConfig.authenticationMode}'
aws eks list-access-entries --cluster-name posturesec-eks
aws eks list-addons --cluster-name posturesec-eks
aws ec2 describe-instances --filters Name=tag:eks:cluster-name,Values=posturesec-eks Name=instance-state-name,Values=running \
  --query 'Reservations[].Instances[].[InstanceId,BlockDeviceMappings[0].Ebs.VolumeId,MetadataOptions.HttpTokens]' --output text
aws ec2 describe-volumes --volume-ids <node-root-volume-id> --query 'Volumes[0].[Encrypted,KmsKeyId,VolumeType,Size]'
for r in $(aws iam list-roles --query "Roles[?starts_with(RoleName,'posturesec')].RoleName" --output text); do
  echo "$r -> $(aws iam get-role --role-name $r --query 'Role.PermissionsBoundary.PermissionsBoundaryArn' --output text)"; done
aws logs describe-log-groups --log-group-name-prefix /aws/eks/posturesec-eks --query 'logGroups[].[logGroupName,kmsKeyId,retentionInDays]'
aws cloudtrail get-trail-status --name posturesec-dev-trail --query '[IsLogging,LatestDeliveryTime,LatestDeliveryError]'
aws guardduty get-detector --detector-id $(aws guardduty list-detectors --query 'DetectorIds[0]' --output text) --query '[Status,FindingPublishingFrequency]'
```
Expected (measured 2026-12-02):
- **Cluster:** `ACTIVE`, version 1.32. Private endpoint `true`; public endpoint `true` but limited to `168.253.117.168/32`, the operator's egress IP. Auth mode `API_AND_CONFIG_MAP`. Add-ons vpc-cni, coredns, kube-proxy and aws-ebs-csi-driver are `ACTIVE`.
- **Nodes:** 2 `Ready`. Both root volumes are encrypted gp3 20 GiB on `alias/posture/dev/ebs`, with IMDSv2 `required`.
- **Boundaries:** all 4 Terraform roles carry `posturesec-workload-boundary`; the deployer carries `posturesec-deployer-boundary`.
- **Log group:** on `alias/posture/dev/logs`, 90-day retention.
- **CloudTrail:** logging, with no delivery error. **GuardDuty:** `ENABLED`.

If the operator's IP changes, the public endpoint refuses kubectl with an i/o timeout. Changing `cluster_endpoint_public_access_cidrs` requires a reviewed plan (§4). **Never set `0.0.0.0/0`.**

---

## 7. Kubernetes deployment

### 7.1 kubeconfig — `EXECUTED 2026-12-02 18:52` · agent

```bash
aws eks update-kubeconfig --name posturesec-eks --region us-east-1 --alias inc007-posturesec-eks --profile posturesec-deployer
kubectl config current-context      # inc007-posturesec-eks
$K get nodes -o wide
$K auth can-i '*' '*' --all-namespaces   # yes (root access entry, lab exception)
```
The kubeconfig stores only an `aws eks get-token` exec stanza with the profile name, never a static credential. Do not copy kubeconfig content into documents or tickets.
Failure: `Unauthorized` means the profile has no access entry. Use the root profile until §3.4, then the deployer.

### 7.2 Manifest changes on the branch — `EXECUTED 18:28 and 18:45` · agent

```bash
sed -i 's|^    targetRevision: feature/sprint-7-gitops-cicd-security$|    targetRevision: warroom/inc-007-secrets-manager-eks-integration|' argocd/application-posturesec.yaml
sed -i -E 's#(posturesec-(backend|frontend)):08e6d9f#\1:73922b0#' k8s/posturesec.yaml
python -c "import yaml;print(len(list(yaml.safe_load_all(open('k8s/posturesec.yaml')))),'docs ok')"
```
- **Why `targetRevision`:** Argo CD must track this branch, because merging into `dev` is not authorised.
- **Why the image change:** `08e6d9f` is the incident image. `73922b0` is the last build published from `dev` (CI run 37035982167), and `origin/dev` is still at `73922b0` (MEASURED 2026-12-03).
- The CI manifest bot (which replaces the first `image:` after `- name: <c>`) remains compatible.

Committed in `5b1d1dc` and pushed 19:01 (§11).

### 7.3 Argo CD v3.6.1 from the vendored manifest — `EXECUTED 19:02` · agent

```bash
$K apply -f argocd/namespace.yaml
$K apply --server-side -n argocd -f argocd/install.yaml        # server-side: argocd-cm exceeds the client-side annotation limit
for d in argocd-server argocd-repo-server argocd-applicationset-controller argocd-dex-server argocd-redis argocd-notifications-controller; do
  $K -n argocd rollout status deploy/$d --timeout=300s; done
$K -n argocd rollout status statefulset/argocd-application-controller --timeout=300s
```
Expected: 7 pods `Running`. The Git repository is public, so Argo CD holds no Git credential.
Failure: `metadata.annotations: Too long` means `--server-side` was forgotten.

### 7.4 External Secrets Operator 2.15.0 (Argo-managed Helm chart) — `EXECUTED 19:04` · agent

```bash
$K apply -f argocd/application-external-secrets.yaml           # chart 2.15.0 pinned, installCRDs, ServerSideApply
$K -n argocd get application external-secrets -o jsonpath='{.status.sync.status}/{.status.health.status}{"\n"}'
$K get crd secretstores.external-secrets.io externalsecrets.external-secrets.io -o name
$K -n external-secrets get sa external-secrets -o jsonpath='{.metadata.annotations}{"\n"}'   # must NOT contain eks.amazonaws.com/role-arn
```
Expected: `Synced/Healthy`, both CRDs, and no IRSA annotation on the controller. ESO authenticates per namespace through `SecretStore.spec.provider.aws.auth.jwt.serviceAccountRef` (`k8s/external-secrets.yaml`).

### 7.5 PostureSec Application — `EXECUTED 19:05` · agent

```bash
$K apply -f argocd/application-posturesec.yaml
$K -n argocd get application posturesec -o jsonpath='{.status.sync.status}/{.status.health.status} {.status.sync.revision}{"\n"}'
$K -n posturesec get secretstore,externalsecret,pods,pvc
```
- **Measured 2026-12-02:** `Synced` at `5b1d1dc`, but `Degraded`: `ghcr-secret` was `SecretSyncedError` and the app pods were `ErrImagePull` (401) because the token did not exist yet. That is the intended fail-closed state.
- **Measured 2026-12-03 10:13:** `Synced/Healthy` at `c4ccdc9`, the last commit that changed deployed content. Commits after it change only docs and tests.

### 7.6 Argo CD UI access — `FUTURE`, OWNER (not done; the UI was never opened)
The UI is not exposed: there is no LoadBalancer or Ingress. Reach it only through a port-forward.

```powershell
kubectl --context inc007-posturesec-eks -n argocd port-forward svc/argocd-server 8443:443
# Browse https://localhost:8443  (self-signed certificate). User: admin.
```
- The initial password is in Secret `argocd/argocd-initial-admin-secret`. **The owner** reads it in their own terminal and sets a new password immediately.
- Then delete the initial secret: `kubectl -n argocd delete secret argocd-initial-admin-secret`.
- Agents must not read it. Never paste it into chat or a document. See `argocd/README.md`. This is outstanding finding 6.

### 7.7 Routine health check — engineer · read-only

```bash
$K -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision
$K -n posturesec get externalsecret,pods,pvc -o wide
$K -n posturesec get events --field-selector type=Warning --sort-by=.lastTimestamp | tail -10
```

```powershell
# equivalent
$ctx = 'inc007-posturesec-eks'
kubectl --context $ctx -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision
kubectl --context $ctx -n posturesec get externalsecret,pods,pvc -o wide
kubectl --context $ctx -n posturesec get events --field-selector type=Warning --sort-by=.lastTimestamp
```
Healthy looks like:
- both applications `Synced/Healthy`;
- both ExternalSecrets `SecretSynced` / `True`;
- DB 1/1, backend 2/2, frontend 2/2 `Running`;
- PVC `Bound`;
- no new Warning events.

---

## 8. ESO synchronisation and Secret inspection without values

### 8.1 Force a refresh — `EXECUTED 2026-12-03 10:09` · agent

```bash
$K -n posturesec annotate externalsecret ghcr-secret force-sync=$(date +%s) --overwrite
for i in $(seq 1 12); do [ "$($K -n posturesec get externalsecret ghcr-secret -o jsonpath='{.status.conditions[0].reason}')" = SecretSynced ] && break; sleep 5; done
$K -n posturesec get externalsecret -o wide
```
Expected: `SecretSynced True`, with `LAST SYNC` a few seconds ago. The refresh interval is 1 h. Use the same commands with `posturesec-db-secret` for the DB secret.

### 8.2 Inspect a Secret's shape, never its values — `EXECUTED 10:10` · agent

```bash
$K -n posturesec get secret ghcr-secret -o jsonpath='{.type}{"\n"}'
$K -n posturesec get secret ghcr-secret -o go-template='{{range $k,$v := .data}}{{$k}} {{end}}{{"\n"}}'          # key names only
$K -n posturesec get secret ghcr-secret -o jsonpath='{.metadata.ownerReferences[0].kind}/{.metadata.ownerReferences[0].name}{"\n"}'
$K -n posturesec get secret ghcr-secret -o jsonpath='{.data.\.dockerconfigjson}' | python -I -c "import sys,json,base64;d=json.loads(base64.b64decode(sys.stdin.read()));[print(r,'fields:',sorted(k for k,v in e.items() if v)) for r,e in d['auths'].items()]"
```
Expected:
- `kubernetes.io/dockerconfigjson`, key `.dockerconfigjson`, owner `ExternalSecret/ghcr-secret`;
- registry `ghcr.io` with fields `auth password username`.

For `posturesec-db-secret`: keys `POSTGRES_DB POSTGRES_PASSWORD POSTGRES_USER`.

**Must not:** use `-o yaml`, `-o json` or `describe` output that includes `data`, or pipe `base64 -d` to the terminal.

### 8.3 ESO failure modes

| Symptom | Cause | Fix |
|---|---|---|
| `SecretSyncedError … Secret does not exist` / `could not get secret data from provider` | The Secrets Manager secret has no value yet | Store it (§5.2 / §5.4), then run §8.1 |
| `SecretStore … not ready` on the first reconcile | The SecretStore was created after the ExternalSecret | Retries on its own (seen 2026-12-02); §8.1 forces it |
| `AccessDenied` in the ESO logs | IRSA annotation, trust or policy mismatch | §9.1–9.2 |
| Event `UpdateFailed ghcr-secret` from before a successful sync | A transient failure from an earlier attempt | Ignore, provided the current condition is `SecretSynced` |

---

## 9. End-to-end validation

### 9.1 IRSA least privilege — `EXECUTED 2026-12-02 19:13` (TESTED) · agent

```bash
bash tests/secrets/inc007_irsa_test.sh                 # committed 2026-12-03; DRY_RUN=1 for a server-side dry run only
```
The script starts a one-shot pod as `posturesec-secrets-reader` (image `public.ecr.aws/aws-cli/aws-cli:2.17.0`, non-root, `HOME=/tmp`), prints the results and deletes the pod.

Expected: identity `assumed-role/posturesec-eks-eso-reader/…`. `describe-secret` and `get-secret-value --query Name` on `posture/dev/database` return OK. `list-secrets`, another secret's ARN, `put-secret-value`, `s3 list-buckets` and `iam list-roles` return `AccessDenied*`.

On 2026-12-02 the same script body ran from a scratch file. The committed version was validated on 2026-12-03 with `bash -n` and a server-side dry run, but not re-run.

### 9.2 IRSA trust and KMS conditions — `EXECUTED 19:17` (TESTED) · agent

```bash
ROLE=arn:aws:iam::955685857950:role/posturesec-eks-eso-reader
try() { aws sts assume-role-with-web-identity --role-arn $ROLE --role-session-name inc007-trust-test --web-identity-token "$1" \
          --query 'AssumedRoleUser.Arn' --output text --no-sign-request 2>&1 | grep -oE "AccessDenied|assumed-role/[^ ]+|InvalidIdentityToken" | head -1; }
T=$($K -n posturesec create token default --audience sts.amazonaws.com --duration 10m);                    echo "default SA: $(try "$T")"
T=$($K -n external-secrets create token external-secrets --audience sts.amazonaws.com --duration 10m);   echo "ESO controller SA: $(try "$T")"
T=$($K -n posturesec create token posturesec-secrets-reader --audience wrong-audience --duration 10m);   echo "reader, wrong aud: $(try "$T")"
T=$($K -n posturesec create token posturesec-secrets-reader --audience sts.amazonaws.com --duration 10m); echo "reader, sts aud: $(try "$T")"
unset T
aws iam simulate-principal-policy --policy-source-arn $ROLE --action-names kms:Decrypt --resource-arns <secrets-key-arn> \
  --query 'EvaluationResults[0].EvalDecision' --output text
aws iam simulate-principal-policy --policy-source-arn $ROLE --action-names kms:Decrypt --resource-arns <secrets-key-arn> \
  --context-entries ContextKeyName=kms:ViaService,ContextKeyValues=secretsmanager.us-east-1.amazonaws.com,ContextKeyType=string \
  --query 'EvaluationResults[0].EvalDecision' --output text
```
Expected:
- default SA → `AccessDenied`; ESO controller SA → `AccessDenied`; wrong audience → `InvalidIdentityToken`; reader SA → `assumed-role/…`;
- KMS: `implicitDeny`, then `allowed`.

The tokens live only in a shell variable for 10 minutes and are never echoed.

### 9.3 Database authentication with the ESO credential — `EXECUTED 19:19` (TESTED) · agent
`pg_hba` trusts localhost, so the test must go through the **Service** address (`scram-sha-256`). The 127.0.0.1 attempt at 19:18 proved nothing.

```bash
$K -n posturesec exec deploy/posturesec-db -- sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -h posturesec-db.posturesec.svc -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "select current_user, inet_client_addr() is not null"'
$K -n posturesec exec deploy/posturesec-db -- sh -c 'PGPASSWORD=wrong-password psql -h posturesec-db.posturesec.svc -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "select 1"' 2>&1 | grep -oE 'password authentication failed for user "[a-z_]+"'
```
Expected: `posturesec_user|t`, then `password authentication failed for user "posturesec_user"`. The second command leaves one expected `FATAL` line in the DB log.

### 9.4 No credential anywhere — `EXECUTED 2026-12-02 19:19` (database); re-run 2026-12-03 for database and GHCR (TESTED) · agent

```bash
python -X utf8 -I tests/secrets/inc007_credential_sweep.py --secret database
python -X utf8 -I tests/secrets/inc007_credential_sweep.py --secret ghcr --extra-glob "C:/Users/user/.claude/projects/**/*.jsonl"
```
Prints `positive control … MATCH`, then `not found` for every source:
- Terraform state; git HEAD and all history; Kubernetes objects other than Secrets;
- posturesec, ESO and Argo logs; CloudTrail `PutSecretValue` events; docs; temp files;
- any `--extra-glob` paths.

`FOUND` anywhere is an incident: stop, and rotate the credential at its owner. Use `python -X utf8`, because `-I` ignores `PYTHONIOENCODING` and the cp1252 console otherwise raises `UnicodeEncodeError`.

### 9.5 Private image pulls and the application path — `EXECUTED 2026-12-03 10:10–10:12` (TESTED) · agent

```bash
# pull recovery after the pull secret exists: delete only the backoff pods (no spec change, so Argo CD sees no drift)
$K -n posturesec get pods | grep -E 'ImagePullBackOff|ErrImagePull'
$K -n posturesec delete pod <backoff-pod> [...] --wait=false
$K -n posturesec rollout status deploy/posturesec-backend; $K -n posturesec rollout status deploy/posturesec-frontend
$K -n posturesec get events --field-selector reason=Pulled -o custom-columns=TIME:.lastTimestamp,OBJ:.involvedObject.name,MSG:.message
$K -n posturesec get pods -l 'app.kubernetes.io/name in (posturesec-backend,posturesec-frontend)' \
  -o jsonpath='{range .items[*]}{.metadata.name} pullSecrets={.spec.imagePullSecrets[*].name} imageID={.status.containerStatuses[0].imageID}{"\n"}{end}'
# read-only HTTP checks (nginx in the frontend proxies /api/ to posturesec-backend:5000)
$K -n posturesec port-forward svc/posturesec-frontend 18080:80 >/dev/null 2>&1 & PF1=$!
$K -n posturesec port-forward svc/posturesec-backend 15000:5000 >/dev/null 2>&1 & PF2=$!; sleep 6
for p in / /api/health /api/posts /api/does-not-exist; do echo "$p $(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18080$p)"; done
curl -s -o /dev/null -w 'backend direct /api/posts %{http_code}\n' http://127.0.0.1:15000/api/posts
kill $PF1 $PF2
$K -n posturesec exec deploy/posturesec-db -- psql -U posturesec_user -d posturesec_db -Atc "select tablename from pg_tables where schemaname='public' order by 1"
for p in $($K -n posturesec get pods -l 'app.kubernetes.io/name in (posturesec-backend,posturesec-frontend)' -o name); do $K -n posturesec logs $p --all-containers --since=30m | tail -15; done
```

```powershell
# equivalent read-only HTTP check (Windows PowerShell 5.1)
$ctx = 'inc007-posturesec-eks'
$pf = Start-Process kubectl -ArgumentList "--context $ctx -n posturesec port-forward svc/posturesec-frontend 18080:80" -PassThru -WindowStyle Hidden
Start-Sleep 6
foreach ($p in '/', '/api/health', '/api/posts', '/api/does-not-exist') {
  try { $c = (Invoke-WebRequest "http://127.0.0.1:18080$p" -UseBasicParsing -TimeoutSec 10).StatusCode } catch { $c = $_.Exception.Response.StatusCode.value__ }
  "$p $c" }
Stop-Process -Id $pf.Id
```
Expected and measured:
- `Successfully pulled image "ghcr.io/…/posturesec-{backend,frontend}:73922b0"`; every app pod has `pullSecrets=ghcr-secret`.
- HTTP: `/` 200, `/api/health` 200, `/api/posts` 200 (`[]`), `/api/does-not-exist` 404, backend direct 200.
- Tables `comments posts sessions users`.
- Backend logs: `DB is ready!`, `Database tables initialized`, `running on port 5000`.

Why `/api/posts` and not `/api/health`:
- `/api/health` does not touch the database.
- `/api/posts` runs a SQL query and returns 500 if it fails.
- `pg_stat_activity` is usually empty, because the `pg` pool closes idle connections.

Not exercised: writes and browser UI flows.

### 9.6 Image digests against CI — `EXECUTED 2026-12-03 10:12` (MEASURED) · agent

```bash
$K -n posturesec get pods -o jsonpath='{range .items[*]}{.status.containerStatuses[0].imageID}{"\n"}{end}' | sort -u
gh run view 37035982167 --repo Posture-Cybersecurity/PostureSec-DevSecOps-Lab --log | grep -oE 'posturesec-(backend|frontend)[^ ]*sha256:[0-9a-f]{64}' | sort -u
```
Measured: the running images and CI run 37035982167 (branch `dev`, push, `73922b0`) have identical digests:
- backend `sha256:af4b76fbdf90a77234cdc983083cd94b0ddf2968a6852776cb8871042723c251`;
- frontend `sha256:ff3e111a72758501e755e854ec93e454f8fc36fe3b2b0f66cfe9ff74be00d68a`.

The manifest still references the **tag**. A tag can be moved by anyone with `write:packages` (§5.5), so pinning to `@sha256:` is outstanding (§15).

---

## 10. CI/CD and PR procedures

Workflow `.github/workflows/ci-cd.yml`:
- Jobs: `lint`, `test`, `dockerfile-lint`, `sca`, `iac-scan`, `image-scan`, `secret-scan` and `pipeline-policy`.
- These feed the aggregator `security-gates` ("Security gates passed"). `build-push` and `update-manifest` (the CI bot) run only after it, and only for `dev` pushes.
- `.github/workflows/security-fixtures.yml` holds the scanner fixtures.
- The green-pipeline hardening is covered by `INC-007-REMEDIATION.md`.

```bash
R=Posture-Cybersecurity/PostureSec-DevSecOps-Lab
gh run list --repo $R --limit 30 --json databaseId,headSha,event,conclusion,headBranch \
  -q '.[]|select(.headBranch=="warroom/inc-007-secrets-manager-eks-integration")|"\(.databaseId) \(.headSha[0:7]) \(.event) \(.conclusion)"'
gh run view <id> --repo $R --json jobs -q '.jobs[]|"\(.conclusion // .status)\t\(.name)"'
gh run view <id> --repo $R --log-failed | grep -oE "Check: CKV2?_AWS_[0-9]+|leaks found: [0-9]+" | sort | uniq -c
gh pr view 65 --repo $R --json state,isDraft,baseRefName,headRefOid
```
(`gh run list --branch …` returned nothing on 2026-12-02; filter the unfiltered list as shown.)

| Run | Commit | Event | Result (MEASURED) |
|---|---|---|---|
| 46931441109 | `bb654c9` | push | failure: IaC + Secret Scan; gates failed; Build & Push skipped |
| 46950036472 / 46951163754 | `5b1d1dc` | push / pull_request | same |
| 46953044968 / 46953060909 | `c4ccdc9` | push / pull_request | failure (job breakdown not recorded) |
| 47084279454 / 47084285867 | `a52ea81` | push / pull_request | cancelled (superseded by the next push) |
| 47084411795 / 47084428019 | `75c2915` | push / pull_request | failure: IaC Security Scan, Secret Scan, Security gates; Build & Push and the CI bot skipped; the other 12 jobs passed |

These failures are **intended**: the gates fail closed on the 8 Terraform, 31 Kubernetes and 4 gitleaks findings (§14).

Draft PR #65 (`EXECUTED 2026-12-02 19:22`, agent):

```bash
gh pr create --repo $R --draft --base dev --head warroom/inc-007-secrets-manager-eks-integration \
  --title "[DRAFT — DO NOT MERGE] INC-007: Secrets Manager + EKS lab integration (PR-gate validation)" --body-file -
```
State on 2026-12-03: OPEN, draft, head `75c2915`, base `dev`.

**Not authorised:** marking it ready, merging, or pushing to `dev` (`origin/dev` = `73922b0`). Also not authorised, because each depends on a merge: the post-merge publish, the manifest-bot digest update, and an Argo sync from `dev`. They remain UNVERIFIED.

---

## 11. Git operations

### 11.1 Rules
- Commit only on `warroom/inc-007-secrets-manager-eks-integration`. Never commit to `warroom/inc-007-green-pipeline` or `dev`. No amend after a push, no force-push, no rebase of published commits.
- Before every commit, scan **each changed file** directly:

  ```bash
  for f in $(git diff --cached --name-only); do docker run --rm -v "$PWD:/repo" ghcr.io/gitleaks/gitleaks:v8.30.1 dir "/repo/$f" --config /repo/.gitleaks.toml --redact --no-banner 2>&1 | grep -E 'scanned|leaks'; done
  ```

  Expect a non-zero `scanned ~N bytes` and `no leaks found` for each file. **Do not rely on `gitleaks git --staged` in this worktree:** the worktree's `.git` is a pointer file to a path the container cannot see, so it scans 0 bytes and reports a vacuous "no leaks found". That vacuous scan was used at 19:01 and 19:32 on 2026-12-02 and at 10:15 on 2026-12-03. Coverage for those pushes comes from §9.4 and from CI's Secret Scan.
- Apply logs are ignored by `*.log` and must be force-added: `git add -f docs/warroom/evidence/inc-007-apply-2026-12-02*.log`.

### 11.2 Commits on the branch (all pushed to `origin/warroom/inc-007-secrets-manager-eks-integration`)

| Commit | Content |
|---|---|
| `bb654c9` | Runtime secrets via Secrets Manager + ESO (IRSA, KMS); smoke test; compose fix |
| `0a9f693` | CI run 46931441109 evidence `[skip ci]` |
| `3ef3341` | Live-environment reconciliation |
| `404c0a8` | Account migration with the MFA-gated deployer role |
| `0f695f4` | Owner-run MFA/access-key bootstrap script |
| `7e2018e` | Original 71-resource plan, cost and security review |
| `3c29073` | Lab hardening (reviewed configuration for plan 1) |
| `5b1d1dc` | Apply fixes (KMS ARN, GuardDuty), app images, secret scripts, evidence |
| `c4ccdc9` | Runbook, inventory, deployment and E2E results |
| `a52ea81`, `75c2915` | GHCR pull and app-path verification; staged-scan correction |
| (this audit) | This runbook rebuild, `tests/secrets/inc007_*`, the GHCR script hint, the doc updates |

Push: `git push origin warroom/inc-007-secrets-manager-eks-integration`. Verify with `git ls-remote origin refs/heads/warroom/inc-007-secrets-manager-eks-integration`, which must equal `git rev-parse HEAD`.

---

## 12. Cost monitoring and resource inventory

### 12.1 Price basis — `EXECUTED 2026-12-02 18:07 and 19:26` · agent
The AWS Pricing API is free to call:

```bash
aws pricing get-products --region us-east-1 --service-code AmazonEKS --filters Type=TERM_MATCH,Field=regionCode,Value=us-east-1 --max-results 20 --output json
# same pattern for AmazonEC2 (t3.medium), AmazonVPC (NAT), awskms, AmazonCloudWatch, AmazonGuardDuty, AWSCloudTrail
```
Result (main doc §11.2):
- about $180–183/month during the 30-day GuardDuty trial, about $183–196/month after it;
- about **$6/day** while the cluster runs.

The largest items are the EKS control plane, 2× t3.medium nodes and the NAT gateway.

### 12.2 Actual spend — `FUTURE`, not tested · owner or engineer
Cost Explorer charges $0.01 per API request. Running it is an owner call; nothing was run.

```bash
aws ce get-cost-and-usage --time-period Start=2026-12-02,End=$(date -u +%F) --granularity DAILY --metrics UnblendedCost \
  --group-by Type=DIMENSION,Key=SERVICE --query 'ResultsByTime[].[TimePeriod.Start,Total.UnblendedCost.Amount]' --output text
```
A Budget alert or the `Project` cost-allocation tag would each be a new billable or account-level setting, so they need owner approval. Neither was created.

### 12.3 Resource inventory
`INC-007-MANUAL-RESOURCE-INVENTORY.md` lists every resource outside Terraform state and how it was reconciled:
- the Tagging API against `terraform state pull`;
- service listings for untagged resources;
- CloudTrail `lookup-events` for the creator.

Refresh it with the method table in that document. The drift check in §4.8 covers resources inside state.

---

## 13. Troubleshooting and recovery

Encountered problems are marked **(seen)**, with when they happened. The others are anticipated.

| Symptom | Cause | Recovery |
|---|---|---|
| Apply: `CreateLogGroup … KMS Key Id could not be found` **(seen 12-02)** | A bare key id was passed where CloudWatch Logs needs an ARN | Full ARN locals (§4.5); re-plan, review, apply |
| Re-plan: GuardDuty features `must be replaced` **(seen)** | AWS-reported `additional_configuration` is ForceNew | `ignore_changes` (§4.5). Do not apply a plan that replaces them. |
| `expected name to be one of […], got RDS_DATA_RISK` **(seen)** | Provider 5.100 enum | Do not model that sub-feature |
| Plan: caller postcondition error | Running as root without `-var allow_root_caller=true` | Use the deployer after §3.4. Root is allowed only under the recorded lab exception. |
| Checksum mismatch before apply | The plan file was regenerated or changed | **Do not apply.** Re-plan, re-review, save new evidence. |
| `Error acquiring the state lock` | A concurrent run, or a crashed run | Confirm nobody else is running Terraform. The owner may then run `terraform force-unlock <LOCK_ID>`. Never `-lock=false` for a write. |
| `checkov: command not found` **(seen)** | Not on PATH | `python -m checkov.main` or the Docker image |
| Git Bash turns `/aws/eks/...` into `C:/Program Files/Git/aws/...` **(seen)** | MSYS path conversion | `MSYS_NO_PATHCONV=1` |
| `kubectl run -i` hangs **(seen)** | stdin attach under Git Bash | Pod spec plus `kubectl logs` (as in `tests/secrets/inc007_irsa_test.sh`) |
| aws-cli pod: `Permission denied: '/.aws'` **(seen)** | Non-root user without a writable HOME | `HOME=/tmp` |
| KMS decrypt probe `InvalidCiphertextException` **(seen)** | No real ciphertext to test with | `iam simulate-principal-policy` with `kms:ViaService` (§9.2) |
| DB auth test passes with any password **(seen)** | Connected over 127.0.0.1, which is `trust` | Connect through the Service DNS name (§9.3) |
| `ErrImagePull` / `401 Unauthorized` **(seen 12-02)** | No pull secret value, or a bad token | §5.4, then §8.1, then delete the backoff pods (§9.5) |
| `FailedToRetrieveImagePullSecret` events **(seen 12-03)** | The pods started before `ghcr-secret` existed | Clears after the sync and pod re-creation |
| Owner script exits 1 / "cannot be found" **(seen 12-03)** | Run from the main checkout | §1.2, §5.4 |
| `gitleaks … --staged` reports `scanned ~0 bytes` **(seen)** | Worktree `.git` pointer not visible in the container | Per-file `dir` scan (§11.1) |
| Python `CERTIFICATE_VERIFY_FAILED` to api.github.com **(seen)** | Microsoft-Store Python trust store | Use `curl` (§5.5) |
| Python `UnicodeEncodeError … cp1252` **(seen)** | Console encoding; `-I` ignores `PYTHONIOENCODING` | `python -X utf8 -I` |
| `gh run list --branch` returns nothing **(seen)** | CLI filter behaviour | Unfiltered list plus a jq filter (§10) |
| `metadata.annotations: Too long` | Large CRDs or ConfigMaps applied client-side | `kubectl apply --server-side` (Argo CD); `ServerSideApply=true` (ESO) |
| kubectl `Unauthorized` or i/o timeout | No access entry for the profile, or the egress IP left `168.253.117.168/32` | §7.1; endpoint CIDR change via a reviewed plan (§6) |
| `pg_stat_activity` shows no backend sessions **(seen)** | The pg pool closed its idle connections | Use `GET /api/posts` (§9.5) |
| Backend `CrashLoopBackOff` after a DB credential change | Postgres kept the old password (set only at initdb) | §5.3 `ALTER USER` procedure |
| PVC `Pending` | EBS CSI IRSA or the StorageClass | `$K -n kube-system logs deploy/ebs-csi-controller -c csi-provisioner`; check the `posturesec-eks-ebs-csi` IRSA role |
| `port-forward … address already in use` | Local port taken | Pick another local port |

---

## 14. Outstanding findings and remediation procedures (main doc §11.4)

| # | Finding | Remediation procedure | Approval |
|---|---|---|---|
| 1 | NetworkPolicies are not enforced (vpc-cni `--enable-network-policy=false`, MEASURED) | vpc-cni add-on `configuration_values = jsonencode({ enableNetworkPolicy = "true" })` in Terraform → reviewed plan (expect an in-place add-on update) → apply → test: a pod outside the policy cannot reach `posturesec-db:5432` | Owner (scope change) |
| 2 | The DB PVC uses `aws/ebs`, not a CMK | A new StorageClass with `kmsKeyId` = the EBS CMK, plus a KMS grant for the EBS CSI role. Changing an existing PVC means data migration (snapshot and restore). | Owner |
| 3 | Root is the operating identity; the root access key exists; root MFA is off | §3.4, then a deployer plan without `allow_root_caller` (removes the root access entry), then delete the root keys and enable root MFA (console) | Owner |
| 4 | Checkov: 8 Terraform findings (2× CKV2_AWS_57 rotation, deferred; 6 on the trail, bucket and GuardDuty) plus 31 Kubernetes findings | Fix, or an owner-reviewed exception file. **Never** a silent `--skip-check`. | Owner |
| 5 | 4 gitleaks findings in the sprint-7 teaching docs (the old DB password) | Redact or keep as teaching evidence. The old password is not valid for this deployment's new DB. | Owner |
| 6 | The Argo CD initial admin secret still exists | §7.6 | Owner |
| 7 | GHCR pull credential: scopes `repo, write:packages` against a pull-only requirement | §5.5 options A, B or C | Owner |
| 8 | Images referenced by tag, not digest | Replace `:73922b0` with the §9.6 digests in `k8s/posturesec.yaml`, commit, let Argo sync, re-run §9.5 | Owner (changes the deployed manifest) |
| 9 | Orphans: 3 old PVC volumes, launch template `lt-01688ce77412df8c8` | Inventory items 9–12; §16.4 | Owner |

---

## 15. Future steps register (none executed)

| Step | Who | Reference |
|---|---|---|
| Decide on the GHCR credential (A, B or C) | owner | §5.5 |
| Admin MFA bootstrap → deployer plan → remove root keys and enable root MFA | owner | §3.4 |
| Rotate the Argo CD admin password; delete the initial secret | owner | §7.6 |
| Digest pin in the manifest | owner approval, then engineer | §14 #8 |
| NetworkPolicy enforcement; PVC CMK | owner approval, then engineer | §14 #1–2 |
| Cost Explorer check | owner | §12.2 |
| DB credential update | admin | §5.3 |
| Merge to `dev`, post-merge publish, manifest bot, Argo sync from `dev` | **NOT AUTHORISED** | §10 |
| Cleanup | owner instruction only | §16 |

---

## 16. Cleanup — Phase A `EXECUTED 2026-12-03 12:57–13:21` (owner-approved) · Phase B `NOT EXECUTED`

Closure report: main doc §12. Verbatim evidence: `docs/warroom/evidence/inc-007-teardown-2026-12-03-record.txt`.
Phase A removed the application infrastructure. Phase B items are owner decisions and each needs its own approval.
Run §1.5 before every step.

### 16.1 A1 — Argo CD applications — `EXECUTED 12:57:12–12:58:14` · agent

```bash
$K -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,FIN:.metadata.finalizers
$K -n argocd delete application posturesec       --wait=true --timeout=300s   # finalizer cascades to the posturesec namespace objects
$K -n argocd delete application external-secrets --wait=true --timeout=300s
$K get pv -o custom-columns=NAME:.metadata.name,RECLAIM:.spec.persistentVolumeReclaimPolicy,PHASE:.status.phase,VOL:.spec.csi.volumeHandle
```
MEASURED: both deleted, `posturesec` namespace NotFound, PV `pvc-247b280d-885b-4cdc-95de-7d6cbd9dcde7` `Retain`/`Released`,
volume `vol-0fe3e549108fc0653` `available`. Argo CD and ESO themselves were not uninstalled; they went with the cluster.

### 16.2 A2 — targeted Terraform destroy — `EXECUTED 13:01:28–13:13:09` · agent

The CloudTrail chain is left out on purpose (11 resources: the trail, its bucket and 6 bucket configs, and the logs CMK with its alias and policy).
It records the teardown; removing it is Phase B.

```bash
cd terraform
T=""; for a in aws_eks_addon.ebs_csi aws_guardduty_detector.this aws_iam_role.ebs_csi aws_iam_role.eso_reader \
  aws_iam_role_policy.eso_reader aws_iam_role_policy_attachment.ebs_csi aws_kms_alias.ebs aws_kms_alias.secrets \
  aws_kms_key.ebs aws_kms_key.secrets aws_kms_key_policy.ebs aws_kms_key_policy.secrets \
  aws_secretsmanager_secret.runtime module.eks module.vpc; do T="$T -target=$a"; done
terraform plan -destroy -input=false -no-color -var allow_root_caller=true $T -out=inc007-destroy-phaseA.tfplan
#   reviewed and approved: Plan: 0 to add, 0 to change, 83 to destroy; sha256 33d810f4de95ec0cd967bbd58050f3e8ceb4840646d1f2c666517db8eb70455c
# Immediately before apply: identity guard, region, `terraform workspace show` (default), state count (94 managed),
# sha256 of the plan file, and a fresh re-plan to another file compared address-by-address (0 differences).
terraform apply -input=false -no-color inc007-destroy-phaseA.tfplan     # saved plan; never -auto-approve, never `terraform destroy`
```
MEASURED: `0 added, 0 changed, 83 destroyed`, exit 0, in 11m41s. The node group took 8m9s, the cluster 2m47s and the NAT 1m2s.
Terraform prints "Applied changes may be incomplete" after any `-target` apply; that is expected.
Afterwards `terraform state list` holds exactly the 11 CloudTrail-chain entries.

### 16.3 Verification — `EXECUTED 13:13–13:19` · agent (read-only)

```bash
aws eks describe-cluster --name posturesec-eks          # ResourceNotFoundException
aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped   # none
aws ec2 describe-nat-gateways --nat-gateway-ids nat-0befa3552ddae3c49 --query 'NatGateways[].State'      # deleted
aws ec2 describe-addresses; aws ec2 describe-vpcs        # no EIPs; only the default VPC
MSYS_NO_PATHCONV=1 aws logs describe-log-groups --log-group-name-prefix /aws/eks      # none (Git Bash rewrites /aws/... without MSYS_NO_PATHCONV)
aws iam list-open-id-connect-providers; aws iam list-instance-profiles               # none
aws kms describe-key --key-id <id> --query KeyMetadata.KeyState                       # PendingDeletion for 00fd8f5f, bdc476a2, 7c1c2d19
aws secretsmanager list-secrets --include-planned-deletion --query 'SecretList[].[Name,DeletedDate]'
aws guardduty list-detectors                                                          # empty
aws cloudtrail get-trail-status --name posturesec-dev-trail --query IsLogging          # true
```
The Tagging API still listed deleted ENIs, instances, volumes and the NAT for some minutes (eventual consistency).
Each of those was checked directly with `describe-*` and returned NotFound or terminated.

### 16.4 A3 — INC-007 database volume — `EXECUTED 13:20:35` · agent

Only after the cluster returns ResourceNotFound and no instance is running. Guarded against deleting the wrong volume:
```bash
V=vol-0fe3e549108fc0653
aws ec2 describe-volumes --volume-ids $V --query 'Volumes[0].[State,length(Attachments),Tags[?Key==`kubernetes.io/created-for/pv/name`].Value|[0]]' --output text
#   must print exactly: available  0  pvc-247b280d-885b-4cdc-95de-7d6cbd9dcde7
aws ec2 delete-volume --volume-id $V && aws ec2 wait volume-deleted --volume-ids $V
```
MEASURED: deleted; `describe-volumes` → `InvalidVolume.NotFound`. The database held 0 rows, so no snapshot was taken.

### 16.5 Phase B — `NOT EXECUTED`; each item needs a separate owner approval

| Item | Command (reference only) | Note |
|---|---|---|
| CloudTrail chain (11 state entries) | `terraform plan -destroy -var allow_root_caller=true -out=phaseB.tfplan` → review → `terraform apply phaseB.tfplan` | **Owner runs it**: it turns off the audit log. The bucket delete fails while it holds logs (no `force_destroy`, by design), so decide on log retention and export first. |
| Orphan volumes (inventory items 9–11) | `aws ec2 delete-volume --volume-id <vol-id>` | Pre-INC-007; ownership uncertain. Snapshot first if the data is wanted. |
| Orphan launch template (item 12) | `aws ec2 delete-launch-template --launch-template-id lt-01688ce77412df8c8` | Free; ownership uncertain |
| Purge secrets before 2026-12-10 | `aws secretsmanager delete-secret --secret-id <name> --force-delete-without-recovery` | Irreversible. Otherwise AWS purges them on 2026-12-10. |
| GHCR token | github.com → Settings → Developer settings → Tokens (classic) → revoke | Closes finding 7 |
| Admin MFA, then root access key | §3.4, then IAM console | Inventory items 4–5 |
| Local kube context | `kubectl config delete-context inc007-posturesec-eks` | Points at a deleted cluster |
| AWS Business Support+ | Billing console | $29.00 charged 2026-12-01 (MEASURED); account-level, not INC-007 |

### 16.6 Do not delete

- `posturesec-tfstate-955685857950` or `posturesec-tf-lock` (other branches use them);
- the IAM boundaries, the deployer role or the admin user (the account's admin path);
- any service-linked role;
- the evidence in `docs/warroom/evidence/`.

### 16.7 Teardown evidence files

| File | Content |
|---|---|
| `inc-007-destroy-phaseA-2026-12-03.txt` | Destroy plan, human-readable |
| `inc-007-destroy-phaseA-2026-12-03.addresses.txt` | The 83 addresses, all `delete` |
| `inc-007-destroy-phaseA-2026-12-03.tfplan` / `.sha256` | The approved plan file and its checksum |
| `inc-007-destroy-phaseA-2026-12-03-apply.log` | The apply output |
| `inc-007-teardown-2026-12-03-record.txt` | A1, pre-checks, re-plan comparison, verification, A3, Cost Explorer extract |

### 16.8 Recreate the environment — `FUTURE`, not tested · engineer with owner approval

The Terraform code, manifests and scripts on this branch are unchanged by the teardown. The CloudTrail chain still exists,
so a fresh plan should only re-create the Phase A set.

```bash
# 0. Worktree on warroom/inc-007-secrets-manager-eks-integration (§1.2); environment (§1.3); identity guard (§1.5)
cd terraform && terraform init -input=false            # same S3 backend and key
# 1. Plan, review and save. Expect about 83 to add, 0 change, 0 destroy. Stop on any change or destroy.
#    After the admin MFA bootstrap, run as the deployer without allow_root_caller (§3.4); until then the root lab exception applies.
terraform plan -input=false -var allow_root_caller=true -out=recreate.tfplan
terraform show -no-color recreate.tfplan > ../docs/warroom/evidence/inc-007-recreate-plan-<date>.txt; sha256sum recreate.tfplan
terraform apply -input=false recreate.tfplan            # after owner approval of the plan and cost (main doc §11.2: about $6/day)
# 2. Secrets: the names posture/dev/database and posture/dev/ghcr are pending deletion until 2026-12-10 13:02 UTC.
#    Before then Terraform cannot create them: wait, or have the owner purge them (§16.5). Do not restore the old values;
#    they were encrypted with the secrets CMK, which is now pending deletion.
#    Then store the values: §5.2 (database, agent) and §5.4 (GHCR, owner script).
# 3. Cluster access and add-ons
aws eks update-kubeconfig --name posturesec-eks --alias inc007-posturesec-eks          # §7.1
#    Argo CD (§7.3), ESO Application (§7.4), posturesec Application (§7.5), ESO force-sync (§8.1)
# 4. Tests: §9.1–9.6 (IRSA, trust/KMS, DB auth, credential sweep, image pulls, digests)
```
New resources get new IDs (VPC, cluster OIDC issuer, KMS keys, the PVC volume), and the database starts empty.
Update the IDs quoted in §6 and the inventory if the environment is rebuilt.

---

## 17. Documentation coverage register (audit of 2026-12-03)

### 17.1 Method
- All 718 recorded tool commands in the session history were extracted with timestamps and descriptions. Token-shaped strings were redacted in the extract, which was then deleted.
- The 250 commands from 2026-12-02 16:34 onward were classified as state-changing, verification or exploratory.
- Every state-changing and verification command was compared with this runbook verbatim.
- Owner terminal activity was read from the desktop terminal panel; it showed only the search for the script.

### 17.2 Coverage

| Procedure | Covered in | Status |
|---|---|---|
| Worktree and branch setup | §1.2, §2.1, §11 | Complete |
| Pre-deployment validation (Checkov, kind/ESO smoke test, compose) | §2.2–2.3 | Complete |
| AWS account and identity verification | §1.5 | Complete |
| IAM admin path, deployer hardening, profiles, boundaries | §3 | Complete |
| Admin MFA bootstrap | §3.4 | Documented; OWNER, not run |
| Terraform init, gates, plans, review, evidence, apply, recovery, drift | §4 | Complete |
| Secrets Manager containers and DB value | §5.1–5.2 | Complete |
| DB value update | §5.3 | Documented; not tested |
| GHCR token creation and storage | §5.4 (storage), §5.5 (scope evidence) | Storage complete. Creation is the owner's own GitHub action; the creation settings are not recorded anywhere (§5.5 E8, INFERRED). |
| ESO sync and Secret inspection without values | §8 | Complete |
| EKS access and workload inspection | §7.1, §7.7 | Complete |
| Pod troubleshooting and image-pull recovery | §9.5, §13 | Complete |
| Private GHCR pull, backend↔DB, frontend↔backend | §9.5 | Complete |
| Digest verification against CI | §9.6 | Complete |
| Argo CD install, sync and health | §7.3–7.5, §7.7 | Complete |
| Argo CD UI access and admin password | §7.6 | Documented; never executed |
| IRSA and trust tests; credential sweep | §9.1–9.4 plus committed scripts | Complete; the scripts are now in the repository |
| CI/CD gates and PR | §10 | Complete |
| Git operations | §11 | Complete |
| Cost (price basis) | §12.1 | Complete |
| Cost (actual spend) | §12.2 | Documented; not run (billable API) |
| Resource inventory | §12.3 and the inventory document | Complete |
| Findings and remediation | §14 | Complete; the procedures are untested |
| Cleanup | §16 | Documented; NOT EXECUTED |

### 17.3 Inconsistencies found between execution and the earlier runbook (now corrected)
1. **Wrong checkout.** The GHCR script path was relative, with no working directory. The owner's terminal shows a search from the main checkout, which does not contain the script, and the first attempt exited with code 1. The script's printed `kubectl` hint also lacked `--context`. The runbook now gives the absolute worktree path (§1.2, §5.4), and both the script header and its hint have been corrected.
2. **Checkov version.** The earlier runbook gave only `python -m checkov.main` (3.4.5). The 18:23 gate actually ran the CI image `bridgecrew/checkov:3.3.29`. Both are now listed (§4.1).
3. **Init flags.** `terraform init` actually ran with `-reconfigure` and `-chdir`. Corrected (§4.1).
4. **Missing review steps.** The plan-review step (`terraform show -json` plus the address and action comparison) and the evidence-saving step were missing. Added (§4.3, §4.6).
5. **Missing original plan.** The original 71-resource scratch-copy plan (18:03–18:09) was not in the runbook. Added (§4.2).
6. **Missing commit before apply.** The commit of the reviewed configuration (`3c29073`) before apply 1 was not documented. Added (§4.3).
7. **Missing manifest edits.** The Argo `targetRevision` change and the image-tag change were not documented as steps. Added (§7.2).
8. **Profile stanzas.** §1.3 described the CLI profiles but did not give the stanzas. Added (§3.3).
9. **Access Analyzer.** The validation of the admin MFA policy and the trust policy was missing. Added (§3.1).
10. **Vacuous gitleaks scan.** The staged gitleaks scan used at three commits scanned 0 bytes. This was already corrected on 2026-12-03 and is now part of the rules (§11.1).
11. **Unreproducible tests.** The IRSA test and the credential sweep existed only in a temporary scratch directory, so they could not be reproduced. Both are now committed under `tests/secrets/`. The sweep now also covers the GHCR token.
12. **Directive with no evidence.** The earlier runbook told the owner to replace the GHCR token without documented evidence. It has been replaced by the investigation and options in §5.5.
13. **DB update caveat.** The DB-update procedure had no note on argument and log exposure. Added (§5.3).
14. **Missing sections.** There were no prerequisites, tool versions, worktree identification, troubleshooting catalogue, cost-monitoring commands, Argo CD UI access or CI run register. All added.

### 17.4 Deliberately not documented
- Exploratory reads of files, greps and listings that changed nothing and whose output is not evidence.
- The INC-005, INC-006 and Sprint 6/7 commands in the same session history, which belong to other workstreams.
- The INC-007 green-pipeline workstream, which is in `INC-007-REMEDIATION.md` on its own branch.
- Secret values, token values, the kubeconfig and the content of the Argo CD admin secret. These never belong in documentation.
