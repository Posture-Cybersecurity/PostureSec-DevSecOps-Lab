# INC-007 Operator Runbook — Secrets Manager + EKS lab deployment

Account `955685857950` · region `us-east-1` · branch `warroom/inc-007-secrets-manager-eks-integration` · date 2026-12-02

This runbook lists the commands **actually used** for the INC-007 lab deployment, in execution order,
plus the owner-run and future commands needed to finish or repeat it, and the cleanup commands.
Exploratory read-only commands (file reads, greps, ad-hoc listing) are omitted unless their output
is evidence.

## 0. Conventions

| Field | Meaning |
|---|---|
| **Status** | `EXECUTED` (ran in this workstream, time UTC) · `OWNER` (must be run by the account owner: needs MFA codes or a token the agent must not handle) · `FUTURE` (not yet run) · `NOT EXECUTED — DESTRUCTIVE` (cleanup, never run) |
| **Where** | `workstation` = operator's Windows host, Git Bash, repo worktree `PostureSec-inc007-secrets-wt` unless stated · `PowerShell` = same host, Windows PowerShell 5.1 |
| **Identity** | `root` = profile `posturesec-deployer` (account root, **owner lab exception 2026-12-02**; root MFA deferred by the owner) · `deployer` = role `posturesec-tf-deployer-lab` via profile `posturesec-tf` (MFA) · `admin` = IAM user `posturesec-admin` (MFA) |
| **Placeholders** | `<GHCR_USERNAME>`, `<READ_PACKAGES_TOKEN>`: typed at a hidden prompt, never on a command line. No secret value appears anywhere in this document. |

Common environment for every Git Bash block (not repeated below):

```bash
export AWS_PROFILE=posturesec-deployer AWS_REGION=us-east-1 AWS_PAGER="" MSYS_NO_PATHCONV=1
# MSYS_NO_PATHCONV stops Git Bash rewriting "/aws/..." and "file://" arguments.
```

**Identity guard (run before every AWS write; EXECUTED before each phase):**

```bash
aws sts get-caller-identity --query '[Account,Arn]' --output text
```
Expected: `955685857950  arn:aws:iam::955685857950:root` (lab exception) — or the deployer
assumed-role ARN once the owner's MFA bootstrap is done. Any other account: **stop**.

---

## 1. IAM: non-root admin path and deployer-role hardening

### 1.1 Admin group/user, deployer trust and inline policy — `EXECUTED 2026-12-02 17:43`
Where: workstation · Identity: root · Needs: `iam:CreateGroup/CreateUser/AttachGroupPolicy/PutGroupPolicy/AddUserToGroup/PutRolePolicy/UpdateAssumeRolePolicy`

```bash
aws iam create-group --group-name posturesec-admins
aws iam attach-group-policy --group-name posturesec-admins --policy-arn arn:aws:iam::aws:policy/AdministratorAccess
aws iam put-group-policy --group-name posturesec-admins --policy-name require-mfa --policy-document file://deploy/iam/admin-force-mfa-policy.json
aws iam create-user --user-name posturesec-admin --tags Key=Project,Value=PostureSec Key=Purpose,Value=admin-replaces-root-keys
aws iam add-user-to-group --group-name posturesec-admins --user-name posturesec-admin
aws iam put-role-policy --role-name posturesec-tf-deployer-lab --policy-name posturesec-tf-deployer-lab-scoped --policy-document file://deploy/iam/deployer-policy.json
aws iam update-assume-role-policy --role-name posturesec-tf-deployer-lab --policy-document file://deploy/iam/deployer-trust-policy.json
```
What: admin group (AdministratorAccess, every action denied without MFA), admin user, deployer
trust = only `user/posturesec-admin` **with MFA ≤ 1 h old**, scoped deployer inline policy.
Expected: group/user ARNs printed; other calls silent (exit 0).

### 1.2 Deny deployer self-modification — `EXECUTED 17:45`
Where: workstation · Identity: root · Needs: `iam:PutRolePolicy`, `access-analyzer:ValidatePolicy`, `iam:SimulatePrincipalPolicy`

```bash
aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY --policy-document file://deploy/iam/deployer-policy.json --query 'length(findings)' --output text
aws iam put-role-policy --role-name posturesec-tf-deployer-lab --policy-name posturesec-tf-deployer-lab-scoped --policy-document file://deploy/iam/deployer-policy.json
aws iam simulate-principal-policy --policy-source-arn arn:aws:iam::955685857950:role/posturesec-tf-deployer-lab \
  --action-names iam:PutRolePolicy --resource-arns arn:aws:iam::955685857950:role/posturesec-tf-deployer-lab \
  --query 'EvaluationResults[0].EvalDecision' --output text
```
Expected: `0` findings; simulation `explicitDeny`.

### 1.3 CLI profiles for the non-root path — `EXECUTED 17:49` (no secrets)
Where: workstation, `~/.aws/config` (backup `~/.aws/config.bak-inc007-20261202`) · Identity: none

Adds profiles `posturesec-admin`, `posturesec-tf` (role + `mfa_serial`, 1 h) and
`posturesec-tf-cached` (`credential_process aws configure export-credentials --profile posturesec-tf --format process`).
Expected: three `[profile …]` stanzas present.

### 1.4 Admin MFA + access key bootstrap — `OWNER` (not yet run: no virtual MFA device exists, 2026-12-02 MEASURED)
Where: PowerShell, owner's own session · Identity: root (last use) · Needs: `iam:CreateVirtualMFADevice/EnableMFADevice/CreateAccessKey`

```powershell
powershell -ExecutionPolicy Bypass -File deploy\iam\bootstrap-admin-mfa.ps1
```
Prompts for two consecutive TOTP codes and stores the admin key in profile `posturesec-admin`
without printing it. Expected last line: `OK: arn:aws:sts::955685857950:assumed-role/posturesec-tf-deployer-lab/terraform`.
After this, Terraform runs with `AWS_PROFILE=posturesec-tf-cached` and **without**
`-var allow_root_caller=true`, and root access keys can be removed (owner, console).

### 1.5 Permissions boundaries — `EXECUTED 18:21–18:22`
Where: workstation · Identity: root · Needs: `iam:CreatePolicy`, `iam:PutRolePermissionsBoundary`, `iam:PutRolePolicy`

```bash
for f in workload-boundary deployer-boundary deployer-policy; do
  aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY --policy-document file://deploy/iam/$f.json --query 'findings[].[findingType,issueCode]' --output text; done
for n in workload deployer; do
  aws iam create-policy --policy-name posturesec-$n-boundary --description "INC-007 permissions boundary ($n), managed in deploy/iam" \
    --policy-document file://deploy/iam/$n-boundary.json --tags Key=Project,Value=PostureSec Key=ManagedBy,Value=deploy-iam; done
aws iam put-role-permissions-boundary --role-name posturesec-tf-deployer-lab --permissions-boundary arn:aws:iam::955685857950:policy/posturesec-deployer-boundary
aws iam put-role-policy --role-name posturesec-tf-deployer-lab --policy-name posturesec-tf-deployer-lab-scoped --policy-document file://deploy/iam/deployer-policy.json
```
Simulations run after (all `simulate-principal-policy` on the deployer role):

| Action | Expected / measured |
|---|---|
| `iam:CreateRole` without boundary | `explicitDeny` |
| `iam:CreateRole` with `iam:PermissionsBoundary=…/posturesec-workload-boundary` | `allowed` |
| `iam:CreatePolicyVersion` on the workload boundary | `explicitDeny` |
| `iam:DeleteRolePermissionsBoundary` | `explicitDeny` |
| `secretsmanager:GetSecretValue` | `explicitDeny` |
| `eks:CreateCluster`, `cloudtrail:CreateTrail`, `guardduty:CreateDetector` | `allowed` |

---

## 2. Terraform

All in `terraform/`. Backend: `s3://posturesec-tfstate-955685857950/eks/terraform.tfstate`,
native S3 lockfile (`use_lockfile = true`). `allowed_account_ids = ["955685857950"]`.

### 2.1 Gates — `EXECUTED` (before each plan)
Where: workstation · Identity: none (Checkov/fmt are local)

```bash
terraform fmt -check -recursive && terraform init -input=false && terraform validate
python -m checkov.main -d terraform --framework terraform --skip-check CKV_AWS_39,CKV_AWS_58 --compact --quiet
```
Expected: fmt/validate clean. Checkov `Passed 132, Failed 8` — the 8 open findings are listed
in the main INC-007 doc §11; none are suppressed. (The two skips are the CI baseline.)

### 2.2 Reviewed plan 1 — `EXECUTED 18:25`
Where: workstation · Identity: root (`allow_root_caller=true` lab exception; the provider-level
postcondition otherwise refuses any caller but the deployer role)

```bash
terraform plan -input=false -no-color -var allow_root_caller=true -out=inc007.tfplan > ../../inc007-plan.txt 2>&1
sha256sum inc007.tfplan
```
Expected: `Plan: 94 to add, 0 to change, 0 to destroy.` Evidence:
`docs/warroom/evidence/inc-007-apply-plan-2026-12-02.{tfplan,txt,addresses.txt,sha256}`
(plan sha256 `68d440ff448a0a5057236d70a36c695ea3ffeaa8e6d73b62b570d57b4d646b23`).

### 2.3 Apply 1 — `EXECUTED 18:27` → **partial failure**
```bash
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ] || exit 1
sha256sum inc007.tfplan | grep -q '^68d440ff448a0a5057236d70a36c695ea3ffeaa8e6d73b62b570d57b4d646b23' || exit 1
terraform apply -input=false -no-color inc007.tfplan > ../docs/warroom/evidence/inc-007-apply-2026-12-02.log 2>&1
```
Result: everything up to the log group was created (97 state entries incl. data sources), then `CreateLogGroup … InvalidParameterException: The specified KMS Key Id could not be found`.
Root cause: `aws_kms_key_policy.<x>.key_id` reads back as the bare key **id**; CloudWatch Logs
requires the key **ARN**. Fix: `local.logs_kms_key_arn` / `local.ebs_kms_key_arn` (ARN built from
the key-policy resource so ordering is kept). A second re-plan also exposed a perpetual
GuardDuty-feature replace (AWS-reported sub-features); fixed with `ignore_changes = [additional_configuration]`.

### 2.4 Reviewed plan 2 (resume) — `EXECUTED 18:36`
```bash
terraform plan -no-color -var allow_root_caller=true -out=inc007-replan.tfplan > <scratch>/replan.txt 2>&1
terraform show -json inc007-replan.tfplan > <scratch>/replan.json   # compared address-by-address with plan 1
```
Expected/measured: `Plan: 19 to add, 0 to change, 0 to destroy.`; every address is a `create`
already present in plan 1. Evidence `inc-007-apply-plan-2026-12-02-resume.*`
(sha256 `7911ffeac16fa52b1fce328ac5a595f8880fa91bcb70b4d65f0c771503db38d8`).

### 2.5 Apply 2 — `EXECUTED 18:38–18:57`
```bash
[ "$(sha256sum inc007-replan.tfplan | cut -c1-64)" = 7911ffeac16fa52b1fce328ac5a595f8880fa91bcb70b4d65f0c771503db38d8 ] || exit 1
terraform apply -no-color -input=false inc007-replan.tfplan
```
Log: `docs/warroom/evidence/inc-007-apply-2026-12-02-resume.log`.
Expected/measured: `Apply complete! Resources: 19 added, 0 changed, 0 destroyed.`, `APPLY EXIT 0`.
Post-check (EXECUTED 19:00): `terraform plan -detailed-exitcode -var allow_root_caller=true -lock=false` → exit `0` (no drift).

---

## 3. Secret values (never on a command line, never printed)

### 3.1 Database credential — `EXECUTED 18:45`
Where: workstation · Identity: root (deployer role is explicitly denied `PutSecretValue` by its boundary — writing values is an admin act) · Needs: `secretsmanager:DescribeSecret/PutSecretValue`, `kms:GenerateDataKey` on `alias/posture/dev/secrets`

```bash
python deploy/secrets/put_database_secret.py --if-empty
aws secretsmanager describe-secret --secret-id posture/dev/database --query 'VersionIdsToStages'   # metadata only
```
How it works: generates `POSTGRES_PASSWORD` with `secrets.token_urlsafe(32)`, writes the JSON to a
`mkstemp` file (mode 600), calls `put-secret-value --secret-string file://<tmp>`, deletes the file.
`--if-empty` refuses to overwrite an existing value.
Expected: `posture/dev/database: new version stored (AWSCURRENT); value not displayed.`

**Updating the value later — `FUTURE`, not tested.** Postgres reads `POSTGRES_PASSWORD` only at
`initdb`, so a new Secrets Manager value must also be set inside the running database:

```bash
python deploy/secrets/put_database_secret.py                       # new version (no --if-empty)
kubectl annotate externalsecret posturesec-db-secret -n posturesec force-sync=$(date +%s) --overwrite
kubectl rollout restart deploy/posturesec-db -n posturesec && kubectl rollout status deploy/posturesec-db -n posturesec
# The new DB pod has the new value in its env; the local socket is trusted, so set it in-pod.
# The value is expanded by the pod's shell, never by the operator's shell or command line.
kubectl exec -n posturesec deploy/posturesec-db -- sh -c 'psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "ALTER USER \"$POSTGRES_USER\" WITH PASSWORD '"'"'$POSTGRES_PASSWORD'"'"'"'
kubectl rollout restart deploy/posturesec-backend -n posturesec
```
Expected: `ALTER ROLE` is suppressed by `-q` (no output), backend becomes Ready. Automated rotation
remains the deferred finding.

### 3.2 GHCR image-pull credential — `OWNER, EXECUTED 2026-12-03 10:06:50 UTC` (version `919d7fb2-…`, `AWSCURRENT`)
> **Finding (MEASURED 2026-12-03, §7.5):** the token actually stored has scopes `repo, write:packages`,
> not `read:packages` only, and expires 2026-12-28. Pulls work, but push and pull credentials are
> **not** separate yet. Replace it: run this script again with a `read:packages`-only PAT, force ESO,
> confirm the scope check in §7.5 shows `read:packages`, then revoke the old token in GitHub.

Where: PowerShell · Identity: root (or admin once bootstrapped) · Needs: `secretsmanager:PutSecretValue`

```powershell
powershell -ExecutionPolicy Bypass -File deploy\secrets\put-ghcr-pull-secret.ps1
```
Prompts: `<GHCR_USERNAME>`, `<READ_PACKAGES_TOKEN>` (hidden). Use a **new classic PAT with only
`read:packages`** (never the revoked token, never `repo`/`write:packages`). Push stays with CI's
own `GITHUB_TOKEN`. Expected: `posture/dev/ghcr updated (value not displayed).`
Then force ESO: `kubectl annotate externalsecret ghcr-secret -n posturesec force-sync=$(date +%s) --overwrite`.

---

## 4. Infrastructure verification — `EXECUTED 18:52–19:00` (all MEASURED)
Where: workstation · Identity: root · Needs: read-only `eks:Describe*/List*`, `ec2:Describe*`, `iam:GetRole`, `logs:Describe*`, `cloudtrail:GetTrail*`, `guardduty:GetDetector`

```bash
aws eks update-kubeconfig --name posturesec-eks --region us-east-1 --alias inc007-posturesec-eks --profile posturesec-deployer
kubectl --context inc007-posturesec-eks get nodes -o wide
aws eks describe-cluster --name posturesec-eks --query 'cluster.{status:status,priv:resourcesVpcConfig.endpointPrivateAccess,pub:resourcesVpcConfig.endpointPublicAccess,cidrs:resourcesVpcConfig.publicAccessCidrs,auth:accessConfig.authenticationMode}'
aws eks list-access-entries --cluster-name posturesec-eks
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
- Cluster `ACTIVE` 1.32; endpoint private `true`, public `true` limited to `168.253.117.168/32`; auth mode `API_AND_CONFIG_MAP`.
- Access entries: the deployer role, `root` (lab exception), plus the EKS node and service roles.
- 2 nodes `Ready`; both root volumes are encrypted gp3 20 GiB on key `bdc476a2-…` (`alias/posture/dev/ebs`), with IMDSv2 `required`.
- All 4 Terraform roles carry `posturesec-workload-boundary`; the deployer carries `posturesec-deployer-boundary`.
- Log group on key `993a64cb-…` (`alias/posture/dev/logs`), 90-day retention.
- CloudTrail `True`, no delivery error. GuardDuty `ENABLED SIX_HOURS`.

## 5. Git: publish the branch Argo CD tracks — `EXECUTED 19:00`
Where: workstation · Identity: GitHub user with push access to the feature branch only

```bash
docker run --rm -v "$PWD:/repo" ghcr.io/gitleaks/gitleaks:v8.30.1 git /repo --staged --config /repo/.gitleaks.toml --redact --no-banner
git commit -F <message-file>
git push origin warroom/inc-007-secrets-manager-eks-integration
```
Expected: `no leaks found`; push `0a9f693..5b1d1dc`. Never push to `dev`.
> **Correction (2026-12-03):** in this worktree that staged scan reports `scanned ~0 bytes`. The worktree's
> `.git` is a pointer file to a path the container cannot see, so the "no leaks found" result is **vacuous**.
> Scan the changed files directly instead:
> `docker run --rm -v "$PWD:/repo" ghcr.io/gitleaks/gitleaks:v8.30.1 dir /repo/<file> --config /repo/.gitleaks.toml --redact --no-banner`.
> Coverage for the earlier pushes comes from the §7.3 sweep (git history and docs) and CI's Secret Scan on
> each push (only the 4 known findings).

## 6. Kubernetes: Argo CD, ESO, application
Where: workstation · Identity: root through EKS access entry `root` (cluster admin; lab exception). Use the deployer-role entry once the MFA bootstrap is done.

### 6.1 Argo CD v3.6.1 (vendored manifest) — `EXECUTED 19:02`
```bash
K="kubectl --context inc007-posturesec-eks"
$K apply -f argocd/namespace.yaml
$K apply --server-side -n argocd -f argocd/install.yaml        # server-side: argocd-cm exceeds the client-side annotation limit
for d in argocd-server argocd-repo-server argocd-applicationset-controller argocd-dex-server argocd-redis argocd-notifications-controller; do
  $K -n argocd rollout status deploy/$d --timeout=300s; done
$K -n argocd rollout status statefulset/argocd-application-controller --timeout=300s
```
Expected: every rollout succeeds and 7 pods are `Running`. The repo is public, so Argo CD needs no Git credential.
**FUTURE (owner):** rotate the Argo CD admin password and delete `argocd-initial-admin-secret` (see `argocd/README.md`). The UI is not exposed; reach it with `kubectl port-forward` only.

### 6.2 External Secrets Operator 2.15.0 — `EXECUTED 19:04`
```bash
$K apply -f argocd/application-external-secrets.yaml
$K -n argocd get application external-secrets -o jsonpath='{.status.sync.status}/{.status.health.status}'
$K get crd secretstores.external-secrets.io externalsecrets.external-secrets.io
$K -n external-secrets get sa external-secrets -o jsonpath='{.metadata.annotations}'   # must NOT carry an IRSA role
```
Expected: `Synced/Healthy`; both CRDs present; the controller service account has no `eks.amazonaws.com/role-arn`.

### 6.3 PostureSec application — `EXECUTED 19:05`
```bash
$K apply -f argocd/application-posturesec.yaml
$K -n argocd get application posturesec -o jsonpath='{.status.sync.status}/{.status.health.status} {.status.sync.revision}'
$K -n posturesec get secretstore,externalsecret,secret,pods,pvc
```
Expected and measured:
- Sync `Synced` at `5b1d1dc`.
- SecretStore `Valid`; `posturesec-db-secret` `SecretSynced` (keys `POSTGRES_DB POSTGRES_PASSWORD POSTGRES_USER`, owned by its ExternalSecret).
- DB pod `Running`, PVC `Bound`.
- **Until §3.2 is done:** `ghcr-secret` shows `SecretSyncedError` (`Secret does not exist`), backend and frontend pods show `ErrImagePull` (`401 Unauthorized`), and the app reports `Degraded`. This is the intended fail-closed state.
- **After §3.2 (2026-12-03, §7.5):** `ghcr-secret` `SecretSynced`, all 4 app pods `Running`, app `Synced/Healthy` at `c4ccdc9`.

## 7. End-to-end tests — `EXECUTED 19:07–19:20`

### 7.1 IRSA least privilege (TESTED)
A one-shot pod on `posturesec-secrets-reader` runs `aws` calls. The script is passed as the container command and logs are read back. Only resource names are queried; no values are printed.

```bash
$K apply -f irsa-pod.json      # image public.ecr.aws/aws-cli/aws-cli:2.17.0, runAsUser 1000, HOME=/tmp
$K -n posturesec logs irsa-test3 && $K -n posturesec delete pod irsa-test3
```
Expected: identity `assumed-role/posturesec-eks-eso-reader/...`. `describe-secret` and `get-secret-value --query Name` on `posture/dev/database` return OK. `list-secrets`, another secret ARN, `put-secret-value`, `s3 list-buckets` and `iam list-roles` return `AccessDenied*`.

Trust tests run from the workstation. Tokens are held in a shell variable only, live 10 minutes and are never echoed:

```bash
T=$($K -n posturesec create token <sa> --audience <aud> --duration 10m)
aws sts assume-role-with-web-identity --role-arn arn:aws:iam::955685857950:role/posturesec-eks-eso-reader \
  --role-session-name inc007-trust-test --web-identity-token "$T" --no-sign-request --query AssumedRoleUser.Arn; unset T
aws iam simulate-principal-policy --policy-source-arn arn:aws:iam::955685857950:role/posturesec-eks-eso-reader \
  --action-names kms:Decrypt --resource-arns <secrets-key-arn> [--context-entries ContextKeyName=kms:ViaService,ContextKeyValues=secretsmanager.us-east-1.amazonaws.com,ContextKeyType=string]
```
Expected:
- `posturesec/default` → `AccessDenied`.
- `external-secrets/external-secrets` → `AccessDenied`.
- Reader SA with a wrong audience → `InvalidIdentityToken`.
- Reader SA with `sts.amazonaws.com` → assumed.
- `kms:Decrypt` is `implicitDeny` without `kms:ViaService=secretsmanager` and `allowed` with it.

### 7.2 Database authentication with the ESO-provided credential (TESTED)
The connection goes through the Service, so `pg_hba` applies `scram-sha-256` (localhost is `trust` and would prove nothing):

```bash
$K -n posturesec exec deploy/posturesec-db -- sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -h posturesec-db.posturesec.svc -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "select current_user, inet_client_addr() is not null"'
$K -n posturesec exec deploy/posturesec-db -- sh -c 'PGPASSWORD=wrong-password psql -h posturesec-db.posturesec.svc -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "select 1"'
```
Expected: `posturesec_user|t`; then `password authentication failed for user "posturesec_user"`.

### 7.3 No credential anywhere (TESTED)
A Python script started with `-I` reads the DB value once into memory and reports only `FOUND` / `not found` for each source:
- Terraform state;
- the git HEAD tree and all history;
- all Kubernetes objects except Secrets;
- DB, ESO and Argo CD logs;
- CloudTrail `PutSecretValue` events;
- docs and evidence;
- the scratch directory;
- leftover temp files.

A positive control (the decoded ESO Secret equals the Secrets Manager value) confirms the matcher works. Expected: every source `not found`; the control `MATCH`.

### 7.4 PR gates fail closed (TESTED)
```bash
gh pr create --draft --base dev --head warroom/inc-007-secrets-manager-eks-integration --title "[DRAFT — DO NOT MERGE] …" --body-file -
gh run view <run-id> --json jobs --jq '.jobs[]|"\(.conclusion)\t\(.name)"'
```
Draft PR #65, created 19:22. The push run `46950036472` and the `pull_request` run `46951163754` behaved the same:
- **failed:** `IaC Security Scan` (Terraform 8 + Kubernetes 31 findings, none suppressed) and `Secret Scan` (4 known findings);
- **failed:** the `Security gates passed` aggregator;
- **skipped:** `Build & Push` (and, on push, the manifest bot).

**Do not merge or mark the PR ready.**

### 7.5 Private image pulls and application path — `EXECUTED 2026-12-03 10:08–10:20 UTC`
Identity: root (`sts get-caller-identity` → `955685857950`, `us-east-1`). Every step reads metadata only; no secret value was printed.

```bash
aws secretsmanager list-secret-version-ids --secret-id posture/dev/ghcr --query 'Versions[].{id:VersionId,stages:VersionStages,created:CreatedDate}'
$K -n posturesec annotate externalsecret ghcr-secret force-sync=$(date +%s) --overwrite
$K -n posturesec get externalsecret -o wide
# key names / registry only (python prints dict keys, never values)
$K -n posturesec get secret ghcr-secret -o jsonpath='{.data.\.dockerconfigjson}' | python -c '<print auths keys and non-empty field names>'
# pods stuck in ImagePullBackOff were deleted so the ReplicaSets retried at once (no Deployment spec change, no Argo drift)
$K -n posturesec delete pod <3 backoff pods> --wait=false
$K -n posturesec rollout status deploy/posturesec-backend; $K -n posturesec rollout status deploy/posturesec-frontend
$K -n posturesec get events --field-selector reason=Pulled
$K -n posturesec get pods -o jsonpath='{...imagePullSecrets, .status.containerStatuses[0].imageID}'
# read-only HTTP checks through port-forwards (frontend nginx proxies /api/ to the backend Service)
$K -n posturesec port-forward svc/posturesec-frontend 18080:80 & $K -n posturesec port-forward svc/posturesec-backend 15000:5000 &
curl -s -w '%{http_code}' localhost:18080/ ; curl localhost:18080/api/health ; curl localhost:18080/api/posts ; curl localhost:18080/api/does-not-exist ; curl localhost:15000/api/posts
$K -n posturesec exec deploy/posturesec-db -- psql -U posturesec_user -d posturesec_db -Atc "select tablename from pg_tables where schemaname='public'"
$K -n posturesec logs <each app pod>; $K -n posturesec logs -l app.kubernetes.io/name=posturesec-db --tail=-1 | grep -iE 'error|fatal'
gh run view 37035982167 --log | grep -oE 'posturesec-(backend|frontend)[^ ]*sha256:[0-9a-f]{64}' | sort -u
# token scope: the token is written into a curl config file (umask 077, scratch dir) and deleted; only the scope header is printed
curl -s -o /dev/null -D - -K <cfg> https://api.github.com/ | grep -iE '^(HTTP/|x-oauth-scopes|github-authentication-token-expiration)'
```
Measured:
- `posture/dev/ghcr`: 1 version, `AWSCURRENT`, created 10:06:50 UTC.
- `ghcr-secret`: `SecretSynced`, type `kubernetes.io/dockerconfigjson`, registry `ghcr.io`, fields `auth password username`, owned by its ExternalSecret. ESO errors since 10:05: 0.
- Pull events: backend and frontend `:73922b0` "Successfully pulled" from ghcr.io (3.5–4.0 s); every app pod uses `imagePullSecrets: ghcr-secret` and the `default` SA. The 401s from before the token and the anonymous 403 (2026-12-02) are the negative controls.
- Running digests: backend `sha256:af4b76fbdf90a77234cdc983083cd94b0ddf2968a6852776cb8871042723c251`, frontend `sha256:ff3e111a72758501e755e854ec93e454f8fc36fe3b2b0f66cfe9ff74be00d68a`. Both are **identical** to the digests CI run `37035982167` (`dev`, push, `73922b0`) published.
- Frontend `/` → 200 (`PostureSec — Posture Cybersecurity`); `/api/health` via nginx → 200 JSON; `/api/posts` via nginx → 200 `[]` (the route queries Postgres and returns 500 on failure); `/api/does-not-exist` → 404; backend `/api/posts` direct → 200.
- Backend logs: `DB is ready!`, `Database tables initialized`, `running on port 5000`; tables `comments posts sessions users` exist (`users`/`sessions` are created only by the backend). Error-like lines: backend 0, frontend 0, DB 1 (the deliberate wrong-password test of §7.2, 2026-12-02 19:19).
- Argo CD `posturesec`: `Synced/Healthy` at `c4ccdc9`.
- **Token scopes: `repo, write:packages`** (expires 2026-12-28 10:32 UTC). The temp config file was confirmed deleted.

## 8. Future steps (not executed)

| Step | Who | Command / action | Unblocks |
|---|---|---|---|
| Replace the GHCR token with a pull-only one | OWNER | §3.2 with a **`read:packages`-only** PAT → force ESO → re-run the §7.5 scope check (expect `X-OAuth-Scopes: read:packages`) → revoke the current `repo, write:packages` token in GitHub | Push/pull credential separation |
| Digest pin in the manifest | operator (needs approval: changes the deployed manifest) | replace `:73922b0` with `@sha256:af4b76fb…c251` (backend) and `@sha256:ff3e111a…d68a` (frontend), both verified in §7.5 | Immutable images |
| Admin MFA bootstrap | OWNER | §1.4, then `AWS_PROFILE=posturesec-tf-cached terraform plan` (without `allow_root_caller`). That plan removes the `root` access entry. | Stop using root |
| Remove root access keys, enable root MFA | OWNER (console) | IAM → Security credentials | Root hardening (deferred) |
| Enable NetworkPolicy enforcement | approval needed | vpc-cni add-on `configuration_values = jsonencode({ enableNetworkPolicy = "true" })` (measured: `--enable-network-policy=false`) | The repo's NetworkPolicies are not enforced today |
| Merge to `dev`, post-merge publish, digest bump, Argo sync from `dev` | **not authorised** | — | E2E items 10–12 |

## 9. Cleanup — `NOT EXECUTED — DESTRUCTIVE`

Run only on the owner's explicit instruction, in this order. Each step is irreversible or costs data.

```bash
# 9.1 Kubernetes first, so cloud resources created by controllers are released
$K -n argocd delete application posturesec            # finalizer cascades to the posturesec namespace objects
$K -n argocd delete application external-secrets
$K delete namespace posturesec external-secrets
$K delete -n argocd -f argocd/install.yaml && $K delete namespace argocd
# 9.2 PVC volume survives (StorageClass reclaimPolicy: Retain) — note its id, then delete after the cluster is gone
aws ec2 describe-volumes --filters Name=tag:kubernetes.io/created-for/pvc/name,Values=posturesec-db-pvc --query 'Volumes[].[VolumeId,State,CreateTime]'
# 9.3 Terraform destroy (review the destroy plan first; save it like the apply plan)
cd terraform && terraform plan -destroy -var allow_root_caller=true -out=destroy.tfplan && terraform apply destroy.tfplan
#      Expect: 3 KMS keys + EKS key scheduled for deletion (30-day window), the CloudTrail bucket delete FAILS while it holds logs
#      (no force_destroy, by design). Decide on log retention before emptying it.
# 9.4 Orphans (owner decision per INC-007-MANUAL-RESOURCE-INVENTORY.md)
aws ec2 delete-volume --volume-id <vol-id>                       # items 9–11, 13
aws ec2 delete-launch-template --launch-template-id lt-01688ce77412df8c8   # item 12
# 9.5 Secret values: the secrets are deleted by destroy with a 7-day recovery window; to purge immediately (irreversible):
aws secretsmanager delete-secret --secret-id posture/dev/database --force-delete-without-recovery
aws secretsmanager delete-secret --secret-id posture/dev/ghcr --force-delete-without-recovery
# 9.6 Local
kubectl config delete-context inc007-posturesec-eks
```
Do **not** delete:
- `posturesec-tfstate-955685857950` or `posturesec-tf-lock` (other branches use them);
- the IAM boundaries, deployer role or admin user (the account's admin path);
- any service-linked role.
