# INC-007 EKS redeployment: manual validation log (2026-12-08)

Every command run for the redeployment, in order, with its purpose, the expected result, what actually
happened and how to check it yourself. Times are UTC. Status words: **PASS**, **FAIL**, **PENDING** (not
run yet), **DEVIATION** (ran, but differs from the plan or from a control; explained).

**Never paste secret values here.** Placeholders: `<GHCR_USERNAME>`, `<GHCR_TOKEN>`, `<DB_PASSWORD>`.
No command below prints a value: secrets are checked by key name, version stage or sync status only.

## 0. Shell setup (every session)

```bash
# Git Bash, in the secrets worktree
cd "/c/Users/user/Documents/Organization/POSTURE/DevSecOps-Training/STUDENT-WORK/PostureSec-inc007-secrets-wt"
export AWS_PROFILE=posturesec-deployer AWS_REGION=us-east-1 AWS_PAGER="" MSYS_NO_PATHCONV=1
K="kubectl --context inc007-posturesec-eks"
```
```powershell
Set-Location C:\Users\user\Documents\Organization\POSTURE\DevSecOps-Training\STUDENT-WORK\PostureSec-inc007-secrets-wt
$env:AWS_PROFILE='posturesec-deployer'; $env:AWS_REGION='us-east-1'; $env:AWS_PAGER=''
$ctx='inc007-posturesec-eks'
```
`MSYS_NO_PATHCONV=1` stops Git Bash turning `/aws/...` arguments into Windows paths.

## Owner decisions for this run (2026-12-08, in chat)

| Decision | Choice |
|---|---|
| Pending-deletion secrets | Purge now (irreversible), Terraform recreates them |
| Kubernetes version / cost | 1.35 (standard support), ≈ $6.5/day; root lab exception as before |
| Spend limit | ≤ $50 and ≤ 5 days; stop and ask before either is reached |
| Image publish path | Merge PR #65 into `dev` through review; CI publishes; digests pinned via a reviewed PR (the bot is blocked by the ruleset); no ruleset change |

---

## Stage 1: Pre-flight (read-only)

### 1.1 Branch, commit, working tree, remote
```bash
git fetch origin && git branch --show-current && git rev-parse HEAD origin/warroom/inc-007-secrets-manager-eks-integration && git status --short | wc -l
```
- **Purpose:** prove you are on the INC-007 branch, at the pushed commit, with nothing uncommitted.
- **Expected:** `warroom/inc-007-secrets-manager-eks-integration`; both SHAs equal; `0`.
- **Actual:** branch as expected; `cd879edf…` = `cd879edf…`; `0`. **PASS**
- **Validate:** `git log --oneline -1` and compare with the branch page on GitHub.

### 1.2 Latest CI result
```bash
gh run list --branch warroom/inc-007-secrets-manager-eks-integration --limit 2 --json databaseId,headSha,event,conclusion
```
- **Purpose:** deploy only a commit whose gates are green.
- **Expected:** `success` for the push and pull_request runs of the head commit.
- **Actual:** runs `48112627778` (push) and `48112641349` (pull_request) on `cd879ed`: `success`. **PASS**
- **Validate:** GitHub → Actions → the run → every job green, including "Security gates passed".

### 1.3 Which workflow builds and pushes images, and when
```bash
sed -n '/^on:/,/^$/p' .github/workflows/ci-cd.yml
grep -n "build-push:\|update-manifest:\|refs/heads/dev" .github/workflows/ci-cd.yml
```
- **Purpose:** find the real trigger instead of assuming one.
- **Expected:** one workflow, `.github/workflows/ci-cd.yml`.
- **Actual:**
  - `on: pull_request → dev`, `push → **`, and no `workflow_dispatch`.
  - `build-push` and `update-manifest` run only when `github.event_name == 'push' && github.ref == 'refs/heads/dev'` and the upstream job succeeded.
  - **Images are published only by a push to `dev`, i.e. a merge.** **PASS** (finding recorded)
- **Validate:** read the `if:` lines of both jobs in the workflow file.

### 1.4 What can be pushed to `dev` (read-only API)
```bash
gh api repos/Posture-Cybersecurity/PostureSec-DevSecOps-Lab/rulesets/21924701 --jq '{name,enforcement,bypass_actors,rules:[.rules[].type]}'
gh pr view 65 --json author,isDraft,mergeStateStatus,reviewDecision
```
- **Purpose:** know which merge and bot paths the ruleset allows before relying on them.
- **Expected:** a ruleset that requires a PR.
- **Actual:**
  - Ruleset `POSTURE-DEMO` is `active`, with rules `deletion`, `non_fast_forward`, `pull_request` (1 approval), `required_status_checks` (`IaC Security Scan`) and `update`.
  - The `update` rule means only its 2 bypass users can update `dev`.
  - PR #65 was authored by the owner's account, so the owner cannot approve it.
  - The CI bot is not a bypass actor, so its push will be rejected.
  - **PASS** (constraint recorded)
- **Validate:** GitHub → Settings → Rules → Rulesets → POSTURE-DEMO.

### 1.5 AWS identity and region
```bash
aws sts get-caller-identity --query '[Account,Arn]' --output text
aws configure get region
```
- **Purpose:** never write to the wrong account.
- **Expected:** `955685857950`, `us-east-1`.
- **Actual:** `955685857950  arn:aws:iam::955685857950:root`; `us-east-1`. **DEVIATION (pre-existing, owner-approved):** the profile is the account root key under the lab exception. `posturesec-admin` still has 0 MFA devices and 0 access keys, so the intended deployer role cannot be used yet.
- **Validate:** `aws iam list-mfa-devices --user-name posturesec-admin`.

### 1.6 Secrets and KMS key status
```bash
aws secretsmanager list-secrets --include-planned-deletion --filters Key=name,Values=posture/dev --query 'SecretList[].[Name,DeletedDate,KmsKeyId]' --output text
aws kms describe-key --key-id <key-id> --query 'KeyMetadata.[KeyState,DeletionDate]' --output text
```
- **Purpose:** check whether Terraform can recreate the secret names.
- **Expected:** unknown before the check. The previous report said pending deletion.
- **Actual:**
  - Both secrets were pending deletion (deleted 2026-12-03 13:01:54 UTC; purge 2026-12-10).
  - Keys `00fd8f5f`, `bdc476a2` and `7c1c2d19` (the secrets key) are `PendingDeletion` until 2027-01-02.
  - The logs key `993a64cb` is `Enabled`.
  - AWS refuses a new secret with a pending name. **Reported; the owner chose to purge (§2.1).**
- **Validate:** same commands.

### 1.7 Kubernetes version support and cost
```bash
aws eks describe-cluster-versions --query 'clusterVersions[].[clusterVersion,versionStatus,endOfStandardSupportDate]' --output text
curl -s https://checkip.amazonaws.com        # must equal terraform.tfvars admin_cidrs
aws budgets describe-budgets --account-id 955685857950
```
- **Purpose:** find costs before creating anything.
- **Expected:** the pinned version in standard support; an allow-listed egress IP; a budget.
- **Actual:**
  - 1.32 has been `EXTENDED_SUPPORT` since 2026-03-23 ($0.60/h control plane); 1.35 is `STANDARD_SUPPORT` until 2027-03-27.
  - The egress IP `168.253.117.168` matches.
  - No budget exists.
  - **Reported. Owner chose 1.35 and a ≤ $50 / ≤ 5-day limit.**
- **Validate:** EKS console → Kubernetes versions; Billing → Budgets.

**Estimated cost (us-east-1 list prices, ESTIMATED):**

| Item | $/day |
|---|---|
| EKS control plane, standard support | 2.40 |
| 2× t3.medium | 2.00 |
| NAT gateway + EIP | ≈ 1.20 |
| EBS volumes (2× node root + 10 GiB DB) | ≈ 0.15 |
| 3 KMS keys | ≈ 0.10 |
| Logs, GuardDuty, Secrets Manager, SNS | ≈ 0.3–0.6 |
| **Total** | **≈ 6–6.5** |

On 1.32 the same stack is ≈ $18.5/day.

---

## Stage 2: Infrastructure

### 2.1 Purge the two pending-deletion secrets (owner-approved, irreversible)
```bash
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ] || exit 1
for s in posture/dev/database posture/dev/ghcr; do
  [ "$(aws secretsmanager describe-secret --secret-id $s --query DeletedDate --output text)" != None ] || { echo "$s not pending - refusing"; exit 1; }
  aws secretsmanager delete-secret --secret-id $s --force-delete-without-recovery --query '[Name,DeletionDate]' --output text
done
```
- **Purpose:** free the names so Terraform can recreate them. The guard refuses any secret that is *not* already pending deletion.
- **Expected:** two lines with the names; afterwards `list-secrets --include-planned-deletion` finds 0 under `posture/dev`.
- **Actual:** both purged at 20:18 UTC; 0 remaining. **PASS**
- **Validate:** `aws secretsmanager list-secrets --include-planned-deletion --filters Key=name,Values=posture/dev`.

### 2.2 Version change in code
```bash
grep -n cluster_version terraform/variables.tf terraform/terraform.tfvars
```
- **Purpose:** deploy 1.35 from Git, not from a command-line override.
- **Expected:** `1.35` in both files.
- **Actual:**
  - The first commit `95a29e0` changed only the default.
  - The first re-plan still showed `version: 1.32`, because `terraform.tfvars` overrides the default.
  - Fixed in `4f43a57`; re-plan shows 1.35.
  - **PASS** (after one correction)
- **Validate:** `terraform show -json <plan> | jq '.resource_changes[]|select(.type=="aws_eks_cluster").change.after.version'`.

### 2.3 Format, validate, plan
```bash
cd terraform
terraform workspace show                              # default
terraform fmt -check -recursive && terraform validate -no-color
terraform plan -input=false -no-color -var allow_root_caller=true -out=inc007-redeploy.tfplan > redeploy-plan.txt
grep '^Plan:' redeploy-plan.txt; sha256sum inc007-redeploy.tfplan
```
- **Purpose:** produce one reviewed, immutable plan file.
- **Expected:**
  - `Success! The configuration is valid.`
  - creates only, apart from 2 additive CloudTrail updates;
  - provider pinned to account `955685857950`.
- **Actual:**
  - `Plan: 98 to add, 2 to change, 0 to destroy.`
  - Updates: `aws_cloudtrail.this` (adds CloudWatch Logs and SNS) and `aws_kms_key_policy.logs` (allows the new log group and SNS).
  - Cluster `1.35`; public endpoint CIDR `168.253.117.168/32`; secrets `posture/dev/database`, `posture/dev/ghcr`.
  - sha256 `aab4d5fd413faf692d8663b41a1ad70674cd39249dbe8a22c2030c7d3b80942c`.
  - **PASS**
- **Validate:** `terraform show inc007-redeploy.tfplan | less` before applying it.

### 2.4 Apply the saved plan
```bash
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ]
sha256sum -c <<< "aab4d5fd413faf692d8663b41a1ad70674cd39249dbe8a22c2030c7d3b80942c *inc007-redeploy.tfplan"
terraform apply -input=false -no-color inc007-redeploy.tfplan > redeploy-apply.log 2>&1
grep '^Apply complete' redeploy-apply.log
```
- **Purpose:** create exactly the reviewed plan. A saved plan cannot drift; `-auto-approve` and `terraform destroy` are never used.
- **Expected:** `Apply complete! Resources: 98 added, 2 changed, 0 destroyed.`
- **Actual:** exactly that, 20:21:02 → 20:47:27 UTC (26 min; the EKS cluster took most of it). **PASS**
- **Validate:** `terraform state list | wc -l` and the checks in 2.5.

### 2.5 Infrastructure health
```bash
aws eks describe-cluster --name posturesec-eks --query 'cluster.[status,version,resourcesVpcConfig.endpointPublicAccess,resourcesVpcConfig.publicAccessCidrs,resourcesVpcConfig.endpointPrivateAccess]'
aws eks list-addons --cluster-name posturesec-eks
aws eks describe-nodegroup --cluster-name posturesec-eks --nodegroup-name <nodegroup> --query 'nodegroup.[status,amiType,instanceTypes,scalingConfig]'
aws cloudtrail get-trail --name posturesec-dev-trail --query 'Trail.[CloudWatchLogsLogGroupArn,SnsTopicARN]'
aws cloudtrail get-trail-status --name posturesec-dev-trail --query '[IsLogging,LatestCloudWatchLogsDeliveryError,LatestNotificationError]'
```
- **Purpose:** check what was created, not just Terraform's exit code.
- **Expected:**
  - cluster `ACTIVE`, 1.35, public endpoint only from the operator IP, private endpoint on;
  - 4 add-ons;
  - node group `ACTIVE`, AL2023, 2× t3.medium;
  - the trail logging to CloudWatch Logs and SNS with no delivery errors.
- **Actual:**
  - `["ACTIVE","1.35",true,["168.253.117.168/32"],true]`;
  - add-ons aws-ebs-csi-driver, coredns, kube-proxy, vpc-cni;
  - node group `ACTIVE`, `AL2023_x86_64_STANDARD`, `t3.medium`, min 2 / max 4 / desired 2;
  - trail → `/aws/cloudtrail/posturesec-dev-trail:*` and `posturesec-dev-trail` topic; `True None None`.
  - **PASS**
- **Validate:** EKS console → Clusters → posturesec-eks → Compute / Add-ons; CloudTrail console → Trails.

---

## Stage 3: Secrets

### 3.1 Database credential (generated; never displayed)
```bash
[ "$(aws sts get-caller-identity --query Account --output text)" = 955685857950 ] || exit 1
python deploy/secrets/put_database_secret.py --if-empty
aws secretsmanager describe-secret --secret-id posture/dev/database --query VersionIdsToStages
ls "${TEMP:-/tmp}" | grep -c '^inc007-db-'
```
- **Purpose:** store `POSTGRES_USER/PASSWORD/DB`. The password comes from `secrets.token_urlsafe(32)` through an owner-only temp file, which is deleted; `--if-empty` refuses to overwrite.
- **Expected:** `new version stored (AWSCURRENT); value not displayed.`; one `AWSCURRENT` version; `0` temp files.
- **Actual:** exactly that (version `196b61e4-…`). **PASS**
- **Validate:** same `describe-secret`; it shows metadata only.

### 3.2 GHCR pull credential (owner only)
```powershell
Test-Path .\deploy\secrets\put-ghcr-pull-secret.ps1          # True
powershell -ExecutionPolicy Bypass -File deploy\secrets\put-ghcr-pull-secret.ps1   # prompts: <GHCR_USERNAME>, then <GHCR_TOKEN> hidden
kubectl --context inc007-posturesec-eks annotate externalsecret ghcr-secret -n posturesec force-sync=$(Get-Date -UFormat %s) --overwrite
```
- **Purpose:** the private GHCR images need a pull credential. The agent never handles the token.
- **Expected:** `AWSCURRENT`; `posture/dev/ghcr updated (value not displayed)`; then `ghcr-secret` `SecretSynced`.
- **Actual:** **PENDING (owner)**.
- **Validate:** `$K -n posturesec get externalsecret ghcr-secret`.

---

## Stage 4: Cluster access and GitOps platform

### 4.1 kubeconfig, nodes, system pods
```bash
aws eks update-kubeconfig --name posturesec-eks --alias inc007-posturesec-eks
kubectl version --client; $K version
$K get nodes -o wide
$K get pods -A
```
- **Purpose:** reach the API through the allow-listed public endpoint as the root access entry.
- **Expected:** 2 nodes `Ready` on v1.35; vpc-cni, coredns, kube-proxy and EBS CSI pods `Running`.
- **Actual:**
  - 2 nodes `Ready` (`v1.35.9-eks`, AL2023, containerd 2.3.7); 10 system pods `Running`. **PASS**
  - **DEVIATION:** the local kubectl is 1.31.0, outside the supported ±1 skew. `choco upgrade kubernetes-cli --version 1.35.10` needs an elevated shell (owner action). Commands so far worked.
- **Validate:** `$K get nodes`.

### 4.2 Argo CD v3.6.1
```bash
$K apply -f argocd/namespace.yaml
$K apply --server-side -n argocd -f argocd/install.yaml
for d in argocd-server argocd-repo-server argocd-applicationset-controller argocd-dex-server argocd-redis argocd-notifications-controller; do
  $K -n argocd rollout status deploy/$d --timeout=300s; done
$K -n argocd rollout status statefulset/argocd-application-controller --timeout=300s
```
- **Purpose:** install Argo CD from the vendored, pinned manifest.
- **Expected:** 7 pods `Running`.
- **Actual:**
  - **First attempt FAIL:** a transient local DNS failure (`lookup …eks.amazonaws.com: no such host`). The script did not stop on the error. Only the `argocd` namespace had been created.
  - `nslookup` then resolved the endpoint, and the retry with `set -e` succeeded: 7/7 `Running`.
  - **PASS** (on retry)
- **Validate:** `$K -n argocd get pods`.

### 4.3 External Secrets Operator 2.15.0 (Argo-managed)
```bash
$K apply -f argocd/application-external-secrets.yaml
$K -n argocd get application external-secrets -o jsonpath='{.status.sync.status}/{.status.health.status}{"\n"}'
$K get crd secretstores.external-secrets.io externalsecrets.external-secrets.io -o name
$K -n external-secrets get sa external-secrets -o jsonpath='{.metadata.annotations}{"\n"}'
```
- **Purpose:** install ESO; the controller itself must hold no AWS identity.
- **Expected:** `Synced/Healthy`; both CRDs; no `eks.amazonaws.com/role-arn` annotation.
- **Actual:** `Synced/Healthy`; both CRDs; only the Argo tracking annotation. **PASS**
- **Validate:** same commands.

### 4.4 SecretStore and ExternalSecrets (IRSA → Secrets Manager)
```bash
$K apply -f k8s/namespace.yaml && $K apply -f k8s/external-secrets.yaml   # pre-created; the posturesec Application adopts them
$K -n posturesec get secretstore,externalsecret
$K -n posturesec get secret posturesec-db-secret -o go-template='{{range $k,$v := .data}}{{$k}}{{"\n"}}{{end}}'   # key NAMES only
```
- **Purpose:** prove the IRSA role can read `posture/dev/database` and that the template renders `backend.env`, before any workload runs.
- **Expected:** SecretStore `Valid`; `posturesec-db-secret` `SecretSynced`; keys `POSTGRES_DB`, `POSTGRES_PASSWORD`, `POSTGRES_USER`, `backend.env`; `ghcr-secret` `SecretSyncedError` until 3.2 is done.
- **Actual:** exactly that. **PASS**
  - **DEVIATION:** the first run of the key listing printed each key's base64 *length* as well as its name. That reveals the password length; no value was printed. The command above lists names only.
- **Validate:** same commands.

---

### 4.5 PR #65 made reviewable; GitOps source and Pod Security in Git
```bash
gh pr ready 65 && gh pr edit 65 --title "INC-007: Secrets Manager + EKS integration, hardened manifests, all gates enforced"
grep -n targetRevision argocd/application-posturesec.yaml      # dev
grep -n pod-security k8s/namespace.yaml                         # enforce/warn/audit: restricted
$K label --dry-run=server ns posturesec pod-security.kubernetes.io/enforce=restricted --overwrite
```
- **Purpose:**
  - prepare the approved publish path: merge, CI publishes, digests pinned;
  - make Argo CD follow `dev`;
  - make the API server reject any pod that breaks the `restricted` standard.
- **Expected:** the PR is ready; commit `8e5efac` passes every gate; the server-side dry run is accepted.
- **Actual:** the PR is ready (`BLOCKED`, `REVIEW_REQUIRED`); CI run `48160991148` `success`; the dry run is accepted. **PASS**
- **Validate:** the PR page; `gh pr checks 65`.

## Stage 5: Build and publish — NOT DONE (paused by the owner before the merge)

Requires PR #65 to be merged into `dev` by a ruleset bypass user (§1.4). Then:
```bash
gh run list --branch dev --event push --limit 1                              # the delivery run for the merge commit
gh run view <run-id> --json jobs --jq '.jobs[]|"\(.conclusion)\t\(.name)"'  # build-push success; update-manifest expected to fail on the ruleset
docker buildx imagetools inspect ghcr.io/posture-cybersecurity/posturesec-devsecops-lab/posturesec-backend:<merge-sha>   # needs a GHCR login
```
Expected: `ghcr.io/…/posturesec-{backend,frontend}:<merge-sha>`, with the digest CI printed matching the registry digest.

## Stage 6: GitOps deployment — NOT DONE (paused)

After a reviewed PR pins the new digests on `dev`:
```bash
$K apply -f argocd/application-posturesec.yaml
$K -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REV:.status.sync.revision
$K -n posturesec get externalsecret,pods,pvc,networkpolicy
```

## Stage 7: Runtime and security validation — NOT DONE (paused)

The commands are ready, and they were run against the same manifests on kind
(`inc-007-k8s-hardening-kind-2026-12-08.txt`). Not run on EKS:
```bash
for d in posturesec-db posturesec-backend posturesec-frontend; do $K -n posturesec exec deploy/$d -- id; done    # uid=10001
$K -n posturesec exec deploy/posturesec-backend -- sh -c 'touch /probe'                                          # Read-only file system
$K -n posturesec exec deploy/posturesec-frontend -- wget -qO- http://127.0.0.1:8080/api/health                   # {"status":"ok",...}
$K -n posturesec exec deploy/posturesec-frontend -- wget -qO- http://127.0.0.1:8080/api/posts                    # [] (DB query)
$K get ns posturesec --show-labels                                                                                # pod-security.kubernetes.io/enforce=restricted
$K -n posturesec get networkpolicy
$K -n posturesec logs deploy/posturesec-backend --tail=50; $K -n posturesec get events --field-selector type=Warning
```
Known gap: on EKS, vpc-cni does not enforce NetworkPolicy unless its network-policy agent is enabled (open finding 1). The policies exist but are not enforced.

---

## Stage 8: Teardown (owner: "Pause; tear down", 2026-12-08)

Same scope as the approved Phase A teardown (main doc §12). The CloudTrail audit chain is **kept**: the
11 original resources plus today's 15 (SNS topic and policy, CloudWatch log group, trail-logs role and policy,
access-log bucket and its 8 configs, trail-bucket logging and notification). Removing it would turn off the audit log.

### 8.1 In-cluster cleanup
```bash
$K -n argocd delete application external-secrets --wait=true --timeout=300s
$K delete ns posturesec --wait=true --timeout=300s
$K get pv; $K get svc -A | grep LoadBalancer        # nothing that would leave AWS resources behind
```
- **Purpose:** remove Kubernetes objects before the cluster, so no controller-owned AWS resources are left behind.
- **Expected:** both deleted; no PVs; no LoadBalancers.
- **Actual:**
  - The Application was deleted; no PVs; no LoadBalancers.
  - **DEVIATION:** `posturesec` stayed `Terminating`: "externalsecrets.external-secrets.io has 2 resource instances". I deleted ESO first, so nothing was left to clear the ExternalSecret finalizers. The right order is the namespace first, then the ESO Application.
  - It holds no AWS resources and went with the cluster.
- **Validate:** `$K get ns posturesec -o jsonpath='{.status.conditions}'` (before the cluster delete).

### 8.2 Targeted destroy plan
```bash
terraform state list > state-before-teardown.txt
T=""; for a in aws_eks_addon.ebs_csi aws_guardduty_detector.this aws_iam_role.ebs_csi aws_iam_role.eso_reader \
  aws_iam_role_policy.eso_reader aws_iam_role_policy_attachment.ebs_csi aws_kms_alias.ebs aws_kms_alias.secrets \
  aws_kms_key.ebs aws_kms_key.secrets aws_kms_key_policy.ebs aws_kms_key_policy.secrets \
  aws_secretsmanager_secret.runtime module.eks module.vpc; do T="$T -target=$a"; done
terraform plan -destroy -input=false -no-color -var allow_root_caller=true $T -out=inc007-teardown-2.tfplan
```
- **Purpose:** destroy everything except the audit chain, as one reviewed plan file.
- **Expected:** 0 add, 0 change, 83 destroy. Every kept state entry must be a CloudTrail-chain resource.
- **Actual:**
  - `Plan: 0 to add, 0 to change, 83 to destroy.`
  - A script compared the plan with the state: 109 managed, 83 deleted, 26 kept, 0 unexpected kept, and no chain resource deleted.
  - sha256 `105ea7a1ec42f9947641b755712fd87f5c6b68f72fd4bec0e4159db541b91639`.
  - **PASS**
- **Validate:** `terraform show inc007-teardown-2.tfplan`.

### 8.3 Apply the destroy plan
```bash
sha256sum -c <<< "105ea7a1ec42f9947641b755712fd87f5c6b68f72fd4bec0e4159db541b91639 *inc007-teardown-2.tfplan"
terraform apply -input=false -no-color inc007-teardown-2.tfplan > teardown-2-apply.log 2>&1
```
- **Purpose:** apply exactly the reviewed plan. `terraform destroy` and `-auto-approve` are never used.
- **Expected:** `Apply complete! Resources: 0 added, 0 changed, 83 destroyed.`; 26 managed entries left in state.
- **Actual:** `Apply complete! Resources: 0 added, 0 changed, 83 destroyed.`, 21:16:49 → 21:28:43 UTC. `terraform state list` holds 26 managed entries: the audit chain. **PASS**
- **Validate:** `terraform state list | grep -v '^data\.'`

### 8.4 Verification
```bash
aws eks list-clusters                                                                     # []
aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'length(Reservations)'   # 0
aws ec2 describe-nat-gateways --query 'length(NatGateways[?State!=`deleted`])'            # 0
aws ec2 describe-addresses --query 'length(Addresses)'                                     # 0
aws ec2 describe-vpcs --query 'Vpcs[].[VpcId,IsDefault]' --output text                    # only the default VPC
aws ec2 describe-volumes --filters Name=status,Values=available,in-use --query 'Volumes[].VolumeId'   # the 3 pre-INC-007 orphans only
MSYS_NO_PATHCONV=1 aws logs describe-log-groups --log-group-name-prefix /aws/eks --query 'length(logGroups)'   # 0
aws iam list-open-id-connect-providers                                                    # []
aws iam list-roles --query 'Roles[?starts_with(RoleName,`posturesec`)].RoleName'          # posturesec-dev-trail-logs, posturesec-tf-deployer-lab
aws guardduty list-detectors                                                              # []
aws secretsmanager list-secrets --include-planned-deletion --filters Key=name,Values=posture/dev --query 'SecretList[].[Name,DeletedDate]'
aws kms describe-key --key-id <key-id> --query KeyMetadata.KeyState
aws cloudtrail get-trail-status --name posturesec-dev-trail --query '[IsLogging,LatestDeliveryError,LatestCloudWatchLogsDeliveryError]'
```
- **Purpose:** check each resource directly in AWS instead of trusting the Terraform exit code.
- **Expected:**
  - no cluster, instance, NAT, EIP, VPC (other than the default), EKS log group or OIDC provider;
  - only the audit-chain role and the deployer role left;
  - the secrets and the 3 new keys pending deletion;
  - the trail still logging.
- **Actual (21:30 UTC):** exactly that. **PASS**
  - Secrets `posture/dev/database` and `posture/dev/ghcr` were deleted at 21:17:13 UTC with a 7-day window, so **their names are blocked until 2026-12-15 21:17 UTC**. Recreating before then needs another purge approval.
  - KMS keys `7b8cc495-…` (secrets), `e2afaa54-…` (EBS) and `b843222f-…` (cluster) are `PendingDeletion` until 2027-01-07.
  - The logs key `993a64cb-…` stays `Enabled`; the trail reports `True None None`.
  - The 3 available volumes `vol-013af51eceff1f916`, `vol-0c34dd451a95e63d4` and `vol-0cd553404c8f10b99` are the pre-INC-007 orphans (inventory items 9–11), untouched.
  - kubeconfig context `inc007-posturesec-eks` now points at a deleted cluster (optional: `kubectl config delete-context inc007-posturesec-eks`).

**Cost of this run (ESTIMATED):**
- About 1 h 10 min of EKS, NAT and nodes, from 20:22 (start of cluster creation) to 21:28 UTC: ≈ $0.35.
- Cost Explorer showed $0.01 for 2026-12-08 at 21:30. It lags by up to 24 h.
- UNVERIFIED: whether the 3 pending-deletion keys bill during their waiting period.

**Remaining run rate (ESTIMATED):**
- About $3.7–4.5/month: 3 orphan volumes ($2.40), the logs key ($1), CloudTrail storage, and CloudWatch Logs ingestion of management events.
- SNS and the access-log bucket are negligible.

## Outcome

| Completion criterion | Status |
|---|---|
| 1. EKS infrastructure healthy | **PASS** (2.5, 4.1), then torn down by owner decision |
| 2. Images rebuilt and pushed | **NOT DONE**: needs the PR #65 merge (paused before it) |
| 3. GitOps reconciled the intended manifests | **NOT DONE** |
| 4. External secrets synchronised | **PARTIAL**: `posturesec-db-secret` synced through IRSA; `ghcr-secret` waited for the owner's token (3.2) |
| 5. Frontend, backend, database operational on EKS | **NOT DONE** (tested on kind only) |
| 6. Application functionality tested on EKS | **NOT DONE** |
| 7. This log contains the exact commands and actual results | **PASS** for every stage that ran |

The deployment is **not complete**. To resume:
1. Wait until 2026-12-15 21:17 UTC (or approve another purge).
2. Re-plan and apply as in Stage 2 (expect 83 to add, 0 change, 0 destroy, because the chain changes are already applied).
3. Stage 3, Stage 4, then the owner merges #65 → Stages 5–7.
