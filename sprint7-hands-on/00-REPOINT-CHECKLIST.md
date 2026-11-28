# Sprint 7 — Re-point to a New AWS Account (offline-prep checklist)

**Why this exists.** The lab account `637551066935` became unreachable on 2026-11-22
(`InvalidClientTokenId`), and re-checked 2026-11-24 with the same result. Everything
account-bound in the lab is still pointed at that dead account. This checklist does the
re-pointing **in the correct order**, so nothing billable is created before the account
is proven able to run worker nodes.

Nothing here creates cost until **Step 7**. Steps 0–6 are free (IAM + S3/DynamoDB pennies at most).

Shell: Git Bash. Run from the repo root: `PostureSec-DevSecOps-Lab`.

---

## Step 0 — Decide the account, then fill these in

```bash
export ACCOUNT_ID=<12-digit-new-account-id>
export AWS_REGION=us-east-1
export LAB_PROFILE=posturesec-deployer      # profile name stays the same; keys change
aws sts get-caller-identity --profile $LAB_PROFILE   # must print the NEW account id
```

> Leave `~/.aws/credentials` alone until you have the new access key. Never paste keys into
> a chat, a commit, or a notebook file.

---

## Step 1 — Quota pre-flight (**do this first — it is what killed 2.5**)

The 2026-11-21 apply failed at the node group with `AsgInstanceLaunchFailures` because the
account had `Running On-Demand Standard vCPU = 0`. Confirm *before* building anything:

```bash
aws service-quotas get-service-quota --profile $LAB_PROFILE --region $AWS_REGION \
  --service-code ec2 --quota-code L-1216C47A \
  --query 'Quota.{Name:QuotaName,Value:Value}' --output table     # On-Demand Standard vCPU

aws service-quotas get-service-quota --profile $LAB_PROFILE --region $AWS_REGION \
  --service-code ec2 --quota-code L-34B43A08 \
  --query 'Quota.{Name:QuotaName,Value:Value}' --output table     # All Standard Spot Instance Requests
```

- Value `>= 4` on either line → you can build the 2×`t3.medium` node group.
- Value `0` → stop. Request an increase (`aws service-quotas request-service-quota-increase …`)
  and wait for approval. Building the control plane anyway costs ~$0.15/hr for zero usable nodes.

---

## Step 2 — Rebuild the deployment role (repeat of Module 1, new account)

Module 1's `posturesec-tf-deployer-lab` role lives in the dead account, so it must be recreated.

```bash
# 2a. template the two policies to the new account id
sed -i "s/637551066935/$ACCOUNT_ID/g" sprint7-hands-on/iam/trust-policy.json
sed -i "s/637551066935/$ACCOUNT_ID/g" sprint7-hands-on/iam/deployer-policy.json
grep -c "$ACCOUNT_ID" sprint7-hands-on/iam/deployer-policy.json    # expect 7
grep -c "$ACCOUNT_ID" sprint7-hands-on/iam/trust-policy.json       # expect 1

# 2b. create role + attach the 12-statement inline policy
aws iam create-role --profile $LAB_PROFILE \
  --role-name posturesec-tf-deployer-lab \
  --assume-role-policy-document file://sprint7-hands-on/iam/trust-policy.json

aws iam put-role-policy --profile $LAB_PROFILE \
  --role-name posturesec-tf-deployer-lab \
  --policy-name posturesec-tf-deployer-lab-scoped \
  --policy-document file://sprint7-hands-on/iam/deployer-policy.json

# 2c. verify (expect 12 statements, all Sids)
aws iam get-role-policy --profile $LAB_PROFILE --role-name posturesec-tf-deployer-lab \
  --policy-name posturesec-tf-deployer-lab-scoped \
  --query 'length(PolicyDocument.Statement)' --output text
```

---

## Step 3 — Remote state backend (new account needs its own bucket + lock table)

```bash
aws s3api create-bucket --profile $LAB_PROFILE --region $AWS_REGION \
  --bucket posturesec-tfstate-$ACCOUNT_ID

aws s3api put-bucket-versioning --profile $LAB_PROFILE \
  --bucket posturesec-tfstate-$ACCOUNT_ID --versioning-configuration Status=Enabled

aws s3api put-bucket-encryption --profile $LAB_PROFILE \
  --bucket posturesec-tfstate-$ACCOUNT_ID \
  --server-side-encryption-configuration \
  '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'

aws s3api put-public-access-block --profile $LAB_PROFILE \
  --bucket posturesec-tfstate-$ACCOUNT_ID \
  --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

aws dynamodb create-table --profile $LAB_PROFILE --region $AWS_REGION \
  --table-name posturesec-tf-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST
```

---

## Step 4 — Re-point Terraform (2 edits in `terraform/provider.tf`)

`backend "s3"` cannot use variables, so the bucket name is edited literally:

```hcl
bucket         = "posturesec-tfstate-<NEW_ACCOUNT_ID>"   # was ...-637551066935
```

and the safety guard:

```hcl
allowed_account_ids = ["<NEW_ACCOUNT_ID>"]               # was ["637551066935"]
```

Verify the guard actually bites (expect an error, that is the point):

```bash
AWS_PROFILE=work terraform -chdir=terraform plan        # should refuse: account not allowed
```

---

## Step 5 — Purge every old-account artefact

```bash
# stale plan from the failed run (built against an empty state — cannot be replayed)
rm -f terraform/tfplan

# old kubeconfig contexts pointing at dead clusters
kubectl config get-contexts
kubectl config delete-context arn:aws:eks:us-east-1:637551066935:cluster/posturesec-eks
kubectl config delete-context arn:aws:eks:us-east-1:219366469043:cluster/posturesec-eks

# local terraform working dir is harmless, but state must come from the new bucket
rm -rf terraform/.terraform
```

Retired, not resolved (the account is unreachable, so these can no longer be fixed by us):
the orphaned `posturesec-eks-ng-default` node group and the DynamoDB lock held by the
interrupted 2026-11-21 apply. Neither exists in the new account.

---

## Step 6 — Re-initialise and read the plan **as a plan**, not a build

```bash
terraform -chdir=terraform init
terraform -chdir=terraform validate          # expect: Success! The configuration is valid.
terraform -chdir=terraform plan -out=tfplan  # expect: 64 to add, 0 to change, 0 to destroy
terraform -chdir=terraform show -no-color tfplan | less   # read the 64 resources before spending
```

Cost at plan time (still $0 — nothing built yet): control plane $0.10/hr + NAT gateway
$0.045/hr + EIP, ≈ **$0.15/hr with no nodes**; adding 2×`t3.medium` ≈ **$0.24/hr** total.

---

## Step 7 — Apply (first billable step — needs explicit approval)

```bash
terraform -chdir=terraform apply tfplan
aws eks update-kubeconfig --profile $LAB_PROFILE --region $AWS_REGION --name posturesec-eks
kubectl get nodes -o wide        # 2 nodes Ready is the success signal 2.5 never reached
```

If the node group fails again, stop immediately and re-read Step 1 — do not leave a
control plane running with zero nodes.

---

## Step 8 — Record it

Append the outcome to `sprint7-hands-on/LEARNING-JOURNAL.md` (Module 2, exercise 2.5/2.6):
account id, quota values seen, plan count, apply result, `kubectl get nodes` output,
live spend. Then continue to Module 3 (networking).
