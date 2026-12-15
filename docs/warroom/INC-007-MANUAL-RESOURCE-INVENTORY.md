# INC-007: inventory of AWS resources not managed by Terraform

Account `955685857950`, `us-east-1` plus IAM (global). Reconciled 2026-12-02 at about 19:30 UTC, after the INC-007 apply.

**Nothing in this list was deleted, imported, modified or adopted while building it.**
Every recommended action is the owner's decision.

> **Closure update, 2026-12-03 13:21 UTC (owner-approved Phase A; main doc §12, runbook §16).** Deleted and verified: item 13 (A3),
> item 18 (with the node group and cluster), item 22 (A1 and the cluster), and the values in items 20–21 (secrets scheduled for deletion,
> purged 2026-12-10). The Phase A KMS keys `00fd8f5f-…`, `bdc476a2-…` and `7c1c2d19-…` are `PendingDeletion` until 2027-01-02.
> Untouched, as instructed: items 1–12, 14–17, 19, 23 and 24. The GuardDuty detector was destroyed; the item 16 service-linked roles remain.

## Method (all MEASURED, read-only, identity `root` under the lab exception)

| Source | Command | What it gave |
|---|---|---|
| Terraform state | `terraform state pull` (S3 backend `eks/terraform.tfstate`) | 122 state entries. A no-op `plan -detailed-exitcode` returned **0** (no drift). |
| Tagging API | `aws resourcegroupstaggingapi get-resources` | 88 tagged ARNs. Each was matched against the IDs/ARNs in state, and those not in state are listed below. |
| Service inventories | `iam list-roles/users/groups/policies --scope Local/list-virtual-mfa-devices`, `s3api list-buckets`, `dynamodb list-tables`, `ec2 describe-volumes/snapshots/addresses/key-pairs/vpcs/launch-templates`, `kms list-keys/describe-key/list-aliases`, `logs describe-log-groups`, `secretsmanager list-secrets`, `ecr describe-repositories`, `ssm describe-parameters`, `iam get-account-summary` | Untagged resources: IAM, DynamoDB, service-linked roles, root keys. There are no snapshots, key pairs, ECR repositories, SSM parameters or OIDC providers outside state. |
| CloudTrail event history | `cloudtrail lookup-events` for `CreateBucket, CreateTable, CreateRole, CreateVolume, CreateUser, CreateAccessKey, CreatePolicy, CreateGroup, PutRolePolicy, UpdateAssumeRolePolicy, CreateCluster, DeleteCluster, ScheduleKeyDeletion` (90-day history, up to 18:27 UTC) and `ResourceName=<id>` | The creator and timestamp of every pre-existing resource. |
| Ownership and impact | `git grep posturesec-tf-lock` across all local worktrees and `origin/*` branches; `ec2 describe-instances` (launch-template use); `kubectl get pvc` | Whether anything still depends on each resource. |

## Inventory

Times are UTC. The "Creator" column comes from CloudTrail `Username`.

| # | Name / ID / ARN | Service · region | Created | Creator | Method | Terraform-managed? | Required? | Recommended action |
|---|---|---|---|---|---|---|---|---|
| 1 | `posturesec-tfstate-955685857950` | S3 · us-east-1 | 2026-11-27 19:06:08 | root | Manual Terraform backend bootstrap, before this workstream | No (backend) | **Yes**: holds this branch's state and its S3 lockfile | Keep. MEASURED: versioning on, SSE-S3, all four public-access blocks on. It has **no bucket policy**; the owner may add a TLS-only deny. |
| 2 | `posturesec-tf-lock` | DynamoDB · us-east-1 | 2026-11-27 19:06:21 | root | Manual | No | Not by this branch (it uses `use_lockfile`). **Yes** for 10+ other branches and worktrees whose `provider.tf` still sets `dynamodb_table` | Keep. Pay-per-request, 0 items, about $0. Do not delete while those branches reference it. |
| 3 | `arn:aws:iam::955685857950:role/posturesec-tf-deployer-lab` | IAM · global | 2026-11-27 19:37:07 | root | Manual. Changed by this workstream on 2026-12-02 (trust: MFA admin only; scoped inline policy; `posturesec-deployer-boundary`) | No, by design (Terraform must not manage its own identity) | **Yes**: the intended Terraform identity | Keep. Switch Terraform to it once item 5 has MFA (runbook §3.4). |
| 4 | Root access key (key ID withheld) | IAM · account root | 2026-11-27 19:02:22 | root | Console | No | **Currently yes**: profile `posturesec-deployer` is the only working credential | **Owner:** delete after the admin MFA bootstrap is verified. Root MFA is off; deferred by the owner. |
| 5 | `arn:aws:iam::955685857950:user/posturesec-admin` | IAM | 2026-12-02 17:43:45 | root (this workstream) | AWS CLI | No | **Yes**: the non-root admin path | **Owner:** run `deploy/iam/bootstrap-admin-mfa.ps1`. MEASURED: it has no MFA device and no access key, so it is not usable yet. |
| 6 | `arn:aws:iam::955685857950:group/posturesec-admins` (AdministratorAccess + inline `require-mfa`) | IAM | 2026-12-02 17:43:33 | root (this workstream) | AWS CLI | No | Yes | Keep. |
| 7 | `arn:aws:iam::955685857950:policy/posturesec-workload-boundary` | IAM | 2026-12-02 18:22:21 | root (this workstream) | AWS CLI (`deploy/iam/workload-boundary.json`) | No, by design (the deployer cannot widen its own ceiling) | **Yes**: boundary on all 4 Terraform-created roles | Keep. Change it only through `deploy/iam/` and review. |
| 8 | `arn:aws:iam::955685857950:policy/posturesec-deployer-boundary` | IAM | 2026-12-02 18:22:26 | root (this workstream) | AWS CLI | No, by design | **Yes**: the deployer role's boundary | Keep. |
| 9 | `vol-0c34dd451a95e63d4` (10 GiB gp3, encrypted with `aws/ebs`, PVC `posturesec-db-pvc`) | EBS · us-east-1 | 2026-11-28 05:10:23 | EBS CSI driver (IRSA web-identity session) | Dynamic PVC provisioning, StorageClass `reclaimPolicy: Retain`, earlier cluster lifecycle | No | No: the current DB uses item 13 | **Owner:** decide whether the old lab DB data is needed; it may hold the previously exposed credential's era. Snapshot if so, then delete. $0.80/month. |
| 10 | `vol-0cd553404c8f10b99` (same) | EBS | 2026-11-28 10:42:31 | EBS CSI driver | Same as item 9 | No | No | Same as item 9. |
| 11 | `vol-013af51eceff1f916` (same) | EBS | 2026-12-01 18:54:38 | EBS CSI driver | Same as item 9 | No | No | Same as item 9. |
| 12 | `lt-01688ce77412df8c8` (`default-20261127202527114900000010`, tagged `ManagedBy=Terraform`) | EC2 launch template | 2026-11-27 20:25:28 | root | Terraform, 2026-11-27 lifecycle; missing from state since then (orphaned) | **No** (not in state, despite the tag) | No: no instance uses it. It has no block-device mapping (the old unencrypted-node pattern) | Delete after owner confirmation. Free; deletion removes confusion. Do not import it. |
| 13 | `vol-0fe3e549108fc0653` (10 GiB gp3, encrypted with **`aws/ebs`**, PVC `posturesec-db-pvc`) | EBS | 2026-12-02 19:05:50 | EBS CSI driver | Dynamic PVC provisioning (this deployment) | No | **Yes**: live DB volume | **Deleted 2026-12-03 13:20 UTC (A3)**; verified `InvalidVolume.NotFound`. The DB held 0 rows. |
| 14 | KMS `37c94b0e-ec9a-41b4-a0b0-32d9ee6ca98f`, `dc59ec82-3188-4746-8c93-7fdb536ce8ab`, `2d5fd93e-398e-4cf1-aff9-b28eaaf74028`, `345852f6-3ad8-49ef-ae0d-d383220dfaf0` (`posturesec-eks cluster encryption key`) | KMS · us-east-1 | 2026-11-27 to 2026-12-01 | root via Terraform (EKS module); `ScheduleKeyDeletion` on each destroy | Terraform-created, removed from state | No | No | None. They are `PendingDeletion` and are deleted by AWS on 2026-12-27, 12-28, 12-28 and 12-31. Cancel only if data encrypted under an old cluster key must be read. |
| 15 | `AWSServiceRoleForAmazonEKS`, `AWSServiceRoleForAmazonEKSNodegroup`, `AWSServiceRoleForAutoScaling` | IAM SLR | 2026-11-27 20:13 / 20:25 / 20:25 | AWS service, on first use | Implicit | No | Yes | Keep (AWS-managed). |
| 16 | `AWSServiceRoleForAmazonGuardDuty`, `AWSServiceRoleForAmazonGuardDutyMalwareProtection` | IAM SLR | 2026-12-02 18:28:08 | GuardDuty, on detector creation in this apply | Implicit | No | Yes, while GuardDuty is enabled | Keep. |
| 17 | `AWSServiceRoleForServiceQuotas`, `…ResourceExplorer`, `…Support`, `…TrustedAdvisor` | IAM SLR | 2026-11-21 to 2026-11-27 | AWS / account setup | Implicit | No | AWS-managed | Keep. |
| 18 | EKS-owned resources of the Terraform node group and cluster: `lt-044d1644e0d9814ed` (EKS copy of the launch template), SG `sg-0d83b2ca57d025fb0` (`eks-cluster-sg-posturesec-eks-…`), ASG, instances `i-0a8714bace57c1de6` and `i-08216542433f68a20`, root volumes `vol-05bb67355d4814abf` and `vol-0b125450f41f085f8` (CMK `alias/posture/dev/ebs`), node/cluster ENIs | EC2 / Auto Scaling · us-east-1 | 2026-12-02 18:50+ | EKS (`AWSServiceRoleForAmazonEKSNodegroup`) | Created by EKS from Terraform resources | Indirectly (lifecycle tied to `aws_eks_node_group` / `aws_eks_cluster`) | — | **Deleted 2026-12-03 with the node group and cluster**; each ID verified NotFound or terminated. |
| 19 | Default VPC `vpc-06c1d8f16f9a287fc` (172.31.0.0/16) | VPC · us-east-1 | Account creation | AWS | Default | No | Unused by this lab | Leave. Deleting a default VPC is an account-level change outside this scope. |
| 20 | `posture/dev/database` **secret value** (version `AWSCURRENT`) | Secrets Manager | 2026-12-02 ~19:4x | root (this workstream) | `deploy/secrets/put_database_secret.py` (file:// input) | Container: yes. **Value: no, by design** | Yes | **Scheduled for deletion 2026-12-03 13:01:54 UTC** (A2, 7-day recovery window). |
| 21 | `posture/dev/ghcr` secret value (version `919d7fb2-…`, `AWSCURRENT`) | Secrets Manager | 2026-12-03 10:06:50 | Owner | Owner script `deploy/secrets/put-ghcr-pull-secret.ps1` | Container: yes. Value: no, by design | **Yes** for app image pulls (working since 2026-12-03) | **AWS copy scheduled for deletion 2026-12-03 13:01:54 UTC** (A2). The token itself is still valid at GitHub; revoking it is an owner action. MEASURED: classic PAT, scopes `repo, write:packages`, expiry 2026-12-28. This exceeds pull-only; see runbook §5.5 for the evidence and options A/B/C. |
| 22 | Kubernetes add-ons installed with kubectl: Argo CD v3.6.1 (`argocd` namespace), Argo Applications `external-secrets` (ESO 2.15.0) and `posturesec` | EKS (in-cluster, not AWS resources) | 2026-12-02 ~19:2x | root (kubectl, access entry `root`) | `kubectl apply` | No | Yes | **Deleted 2026-12-03**: Applications by A1 (12:57–12:58 UTC), everything else with the cluster. |
| 23 | Account billing artefact `payment-instrument:2ac00180-…` (Tagging API) | AWS Payments | — | Account owner | Billing | No | Account-level | Out of scope; listed only for completeness. |
| 24 | Workstation only: `~/.aws/config` profiles `posturesec-admin`, `posturesec-tf`, `posturesec-tf-cached` (backup `config.bak-inc007-20261202`); kubeconfig context `inc007-posturesec-eks` | Local | 2026-12-02 | This workstream | File edit / `aws eks update-kubeconfig` | n/a | Yes | Keep. No secrets are in these entries. The kube context now points at a deleted cluster (optional removal, runbook §16.5). |

## Terraform-created resources confirmed in state (summary)

- VPC, subnets, route tables, IGW, NAT and EIP.
- EKS cluster, node group and launch template `lt-0bcaf4a2aa9153af1`.
- Add-ons: vpc-cni, coredns, kube-proxy, aws-ebs-csi-driver.
- Access entries for the deployer role and root.
- OIDC provider.
- IAM roles (cluster, node, EBS CSI, ESO reader), all with the workload boundary.
- KMS keys: secrets, EBS, logs and EKS cluster, plus their aliases.
- Secrets Manager containers.
- CloudTrail trail and bucket, GuardDuty detector and features.
- EKS log group.

Every tagged ARN in this set matched state, and the drift check was clean.

## Not reconciled (UNVERIFIED)

- Regions other than us-east-1 were not swept for non-EKS resources; an earlier EKS sweep of all regions found none.
- The multi-region trail will record any future activity there.
- CloudTrail event history covers 90 days, management events only.
