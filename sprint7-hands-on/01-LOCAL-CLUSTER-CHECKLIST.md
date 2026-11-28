# Sprint 7 — Local Cluster Track (Modules 5–9 without AWS)

**Why this exists.** As of 2026-11-25 the lab AWS account is still unreachable (`InvalidClientTokenId`)
and the only working profile (`work`) carries explicit denies on `eks:ListClusters` and
`s3:ListAllMyBuckets`. Modules 3, 4 and 10 genuinely need AWS. Modules 5–9 (Kubernetes, Argo CD,
the six CI/CD gates, GitOps image promotion, secret handling) do **not** — they need a cluster,
not EKS.

The 2026-11-24 audit concluded "no local fallback" because no `kind`/`k3d`/`k3s` binary is installed.
That was half right: the *driver* is missing, but **Docker Desktop is running** (server 29.8.1) and
the backend depends only on PostgreSQL (`pg`, no AWS SDK). So one `kind` install closes the gap.

Nothing here needs AWS, costs nothing, and touches no tracked file.

Shell: Git Bash. Run from repo root: `PostureSec-DevSecOps-Lab`.

---

## Scope — read this before starting

| Exercise | Local? | Why |
|---|---|---|
| Module 5 — Kubernetes objects, PVC, NetworkPolicy | ✅ | identical API surface |
| Module 6 — Argo CD install + sync | ✅ | vendored `argocd/install.yaml` (v3.6.1) |
| Module 7 — six CI/CD gates | ✅ | runs on Actions/PRs, not the cluster |
| Module 8 — GitOps image promotion | ✅ | Argo watches Git; cluster irrelevant |
| Module 9 — secret security | ✅ | Secret/ExternalSecret shape is the same |
| Module 3 — VPC/subnets/NAT | ❌ | AWS-only |
| Module 4 — EKS/IRSA/addons | ❌ | AWS-only; local run proves nothing about IRSA |
| Module 10 — apply/teardown | ❌ | needs the real account |

**What a local run does not prove:** IRSA, EBS CSI, node-group/quota behaviour, `allowed_account_ids`.
Never record a local pass as an EKS pass. Label the evidence "kind" in the journal.

---

## Step 0 — Confirm the two prerequisites

```bash
docker info --format '{{.ServerVersion}}'      # expect 29.x; if this errors, start Docker Desktop
kind version || echo "kind not installed"      # expect: not installed
```

---

## Step 1 — Install kind (single static binary, no admin, no cost)

```bash
winget install --id Kubernetes.kind -e       # Git Bash; or: choco install kind
kind version                                 # re-open the shell if PATH has not refreshed
```

---

## Step 2 — Create the cluster with the NodePort mapped to the host

The frontend Service is `NodePort` (30080). kind runs in Docker, so the port must be published
at cluster creation — it cannot be added later.

```bash
cat > /tmp/kind-posturesec.yaml <<'EOF'
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
name: posturesec
nodes:
  - role: control-plane
    extraPortMappings:
      - containerPort: 30080
        hostPort: 30080
        protocol: TCP
EOF

kind create cluster --config /tmp/kind-posturesec.yaml
kubectl config use-context kind-posturesec
kubectl get nodes -o wide
```

`kubectl get nodes` → one `Ready` node is the local equivalent of the 2-node signal Module 2 never reached.

> **Correction (2026-11-26 first run):** the tracked frontend Service does **not** pin `nodePort`, so
> Kubernetes allocates one at random (31405 on the first run) and the 30080 host mapping is unused.
> The local copy below pins `nodePort: 30080`. Without that, use `kubectl port-forward` instead.

---

## Step 3 — Make the local manifest (4 field changes, not 1)

This is the whole Module 5 storage lesson in one line: the PVC stays `10Gi`, `ReadWriteOnce`,
`WaitForFirstConsumer`; only the provisioner that satisfies it changes. But the tracked manifest
needs three more local-only edits, or the pods never start:

| Field | Tracked (EKS) | Local (kind) | Why |
|---|---|---|---|
| StorageClass `provisioner` | `ebs.csi.aws.com` | `rancher.io/local-path` | no EBS CSI in kind |
| `imagePullPolicy` ×2 | `Always` | `IfNotPresent` | otherwise GHCR is contacted and 401s |
| frontend `nodePort` | *(unset → random)* | `30080` | must match the kind `extraPortMapping` |

```bash
# produce a local copy; do NOT edit the tracked manifest
sed -e 's|provisioner: ebs.csi.aws.com|provisioner: rancher.io/local-path|' \
    -e 's|imagePullPolicy: Always|imagePullPolicy: IfNotPresent|' \
    k8s/posturesec.yaml > /tmp/posturesec-local.yaml

# add the pinned NodePort under the frontend Service's targetPort: 8080
# (edit /tmp/posturesec-local.yaml; expect 4 changed fields total)
diff k8s/posturesec.yaml /tmp/posturesec-local.yaml
```

> `rancher.io/local-path` already ships with kind as the `standard` class. Pointing the existing
> `posturesec-ebs-sc` at it keeps the manifest's own class name, so no second StorageClass and no
> default-class ambiguity. `parameters:` (gp3/encrypted) is ignored by local-path — harmless.

---

## Step 4 — Namespace, secrets, workload

```bash
kubectl apply -f k8s/namespace.yaml

# DB secret — generate a throwaway password, never reuse the real one
kubectl create secret generic posturesec-db-secret -n posturesec \
  --from-literal=POSTGRES_USER=posturesec_user \
  --from-literal=POSTGRES_PASSWORD="$(openssl rand -base64 24)" \
  --from-literal=POSTGRES_DB=posturesec_db

# Image pull secret — ONLY if you have a token with read:packages. The repo's GHCR
# packages are private and a plain `gh` login is NOT enough (401 on the token endpoint).
cp k8s/ghcr-secret.yaml.example k8s/ghcr-secret.yaml   # fill in, apply, then delete the file
kubectl apply -f k8s/ghcr-secret.yaml

kubectl apply -f /tmp/posturesec-local.yaml
kubectl -n posturesec get pods -w
```

**If you have no `read:packages` token** (the 2026-11-26 situation), build the two images from the
repo and load them into the node under the exact tags the manifest references. The manifest's
`imagePullPolicy` must already be `IfNotPresent` (Step 3) or this is ignored.

```bash
docker build -t ghcr.io/posture-cybersecurity/posturesec-devsecops-lab/posturesec-backend:ab0403d backend
docker build -t ghcr.io/posture-cybersecurity/posturesec-devsecops-lab/posturesec-frontend:ab0403d frontend
kind load docker-image ghcr.io/posture-cybersecurity/posturesec-devsecops-lab/posturesec-backend:ab0403d --name posturesec
kind load docker-image ghcr.io/posture-cybersecurity/posturesec-devsecops-lab/posturesec-frontend:ab0403d --name posturesec
kubectl -n posturesec rollout restart deploy/posturesec-backend deploy/posturesec-frontend
```

Success signal: `posturesec-db`, `posturesec-backend` and `posturesec-frontend` all `Running`,
and `posturesec-db-pvc` `Bound` (proves Step 3 worked).

```bash
kubectl -n posturesec get pvc                       # expect Bound
curl -s localhost:30080 | head -5                   # frontend over the mapped NodePort
```

If a pod is `ImagePullBackOff`, either the ghcr package is private (fix the secret if you own a
`read:packages` token) or the loaded image is being bypassed because `imagePullPolicy` is still
`Always` (Step 3). In the 2026-11-26 run the cause was private packages + no token → local build.

---

## Step 5 — Argo CD on the local cluster (Module 6)

Two traps are known: the install manifest carries **no `namespace:` fields** (so `-n argocd` is
mandatory or everything lands in `default`), and client-side apply fails on the Applicationset CRD
(*metadata.annotations: Too long … 262144 bytes*). Use server-side apply with an explicit namespace.

```bash
kubectl apply -f argocd/namespace.yaml
kubectl apply -n argocd --server-side --force-conflicts -f argocd/install.yaml
kubectl -n argocd rollout status deploy/argocd-server --timeout=300s

kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo

kubectl -n argocd port-forward svc/argocd-server 8080:443
# https://localhost:8080  user: admin
```

Then point an Application at a Git source that actually matches the local manifest. The tracked
`application-posturesec.yaml` targets the EKS `k8s/` path on GitHub, so syncing it locally would
revert Step 3 and unbound the PVC. For a faithful local loop, serve a copy of the local manifest
from an in-cluster git daemon (the instructor demo's pattern):

```bash
# alpine/git has NO `git daemon` (Alpine splits it into the git-daemon package)
docker build -q -t local/git-daemon:1 - <<'EOF'
FROM alpine/git:latest
RUN apk add --no-cache git-daemon
EOF
kind load docker-image local/git-daemon:1 --name posturesec

# a bare repo whose manifests/ holds the Step 3 copy + k8s/namespace.yaml
kubectl -n posturesec run git-server --image=local/git-daemon:1 --restart=Never --port=9418 \
  --command -- sh -c 'mkdir -p /git && exec git daemon --base-path=/git --export-all --reuseaddr --verbose'
kubectl -n posturesec wait --for=condition=Ready pod/git-server --timeout=180s
# kubectl cp the bare repo, then expose it on a ClusterIP Service port 9418
```

Application source: `repoURL: git://git-server.posturesec.svc.cluster.local:9418/posturesec.git`,
`path: manifests`, `targetRevision: main`, destination namespace `posturesec`, automated
`prune` + `selfHeal`.

```bash
kubectl -n argocd get applications        # expect Synced / Healthy
kubectl -n posturesec scale deploy/posturesec-frontend --replicas=1
# wait ~45s: selfHeal restores 2 replicas with no human action
```

---

## Step 6 — Tear down (also the Module 10 local rehearsal)

```bash
kind delete cluster --name posturesec
rm -f k8s/ghcr-secret.yaml /tmp/posturesec-local.yaml /tmp/kind-posturesec.yaml
docker system df            # reclaimable space after delete
```

`kind delete` removes the node container, the PV data and the secrets in one step — the safest
possible rehearsal of the "destroy everything, leave nothing billing" lesson.

---

## Step 7 — Record it

Append to `sprint7-hands-on/LEARNING-JOURNAL.md` under Modules 5–9: cluster version, node status,
PVC `Bound` proof, pod states, Argo sync result, and the explicit note **"local (kind) — not EKS"**.
Leave Modules 3/4/10 marked blocked until a real account exists.
