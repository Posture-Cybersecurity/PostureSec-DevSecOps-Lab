#!/usr/bin/env bash
# INC-007 local proof of the runtime-secret path, no AWS needed:
#   ESO (pinned chart) -> the committed ExternalSecrets in k8s/external-secrets.yaml
#   -> posturesec-db-secret + ghcr-secret -> the committed db + backend Deployments
#   -> backend creates its tables in Postgres and serves /api/posts.
# Only the SecretStore is swapped for ESO's `fake` provider (AWS stand-in); the
# AWS SecretStore itself is checked by server-side dry-run against the real CRD.
# Test values are random per run and never printed. Usage (repo root):
#   bash tests/secrets/kind_eso_smoke.sh      # KEEP=1 to keep the cluster
set -euo pipefail
CLUSTER=inc007-eso-smoke
CTX=kind-$CLUSTER
ESO_VERSION=$(sed -n 's/.*targetRevision: *\([0-9.]*\).*/\1/p' argocd/application-external-secrets.yaml)
K="kubectl --context $CTX"
PY=${PYTHON:-python3}
cleanup() { [ "${KEEP:-0}" = 1 ] || kind delete cluster --name "$CLUSTER" >/dev/null 2>&1; }
trap cleanup EXIT

kind create cluster --name "$CLUSTER" --wait 120s >/dev/null
helm --kube-context "$CTX" install external-secrets external-secrets \
  --repo https://charts.external-secrets.io --version "$ESO_VERSION" \
  -n external-secrets --create-namespace --set installCRDs=true --wait --timeout 5m >/dev/null
echo "ESO $ESO_VERSION installed"

docker build -q -t posturesec-backend:smoke ./backend >/dev/null
kind load docker-image posturesec-backend:smoke --name "$CLUSTER" >/dev/null
$K apply -f k8s/namespace.yaml >/dev/null

# 1. Committed manifests (AWS SecretStore included) are valid against the CRDs.
$K apply --dry-run=server -f k8s/external-secrets.yaml >/dev/null
echo "PASS dry-run: k8s/external-secrets.yaml accepted by ESO $ESO_VERSION CRDs"

# 2. Functional: same ExternalSecrets, fake provider in place of AWS.
DBPW=$(openssl rand -hex 24); GHTOKEN=$(openssl rand -hex 20)
$PY - "$DBPW" "$GHTOKEN" <<'EOF' | $K apply -f - >/dev/null
import json, sys, yaml
dbpw, tok = sys.argv[1:3]
docs = [d for d in yaml.safe_load_all(open("k8s/external-secrets.yaml")) if d]
for d in docs:
    if d["kind"] == "SecretStore":
        d["spec"] = {"provider": {"fake": {"data": [
            {"key": "posture/dev/database", "value": json.dumps({
                "POSTGRES_USER": "posturesec_user", "POSTGRES_PASSWORD": dbpw,
                "POSTGRES_DB": "posturesec_db", "UNRELATED": "must-not-leak"})},
            {"key": "posture/dev/ghcr", "value": json.dumps({"username": "ci-smoke", "token": tok})},
        ]}}}
app = [d for d in yaml.safe_load_all(open("k8s/posturesec.yaml")) if d]
for d in app:
    name = d["metadata"]["name"]
    if d["kind"] == "Deployment" and name == "posturesec-db":
        d["spec"]["template"]["spec"]["volumes"] = [  # no EBS in kind: swap only the PVC
            {"name": "db-storage", "emptyDir": {}} if v["name"] == "db-storage" else v
            for v in d["spec"]["template"]["spec"]["volumes"]]
        docs.append(d)
    elif d["kind"] == "Deployment" and name == "posturesec-backend":
        d["spec"]["replicas"] = 1
        c = d["spec"]["template"]["spec"]["containers"][0]
        c["image"], c["imagePullPolicy"] = "posturesec-backend:smoke", "IfNotPresent"
        docs.append(d)
    elif d["kind"] == "Service" and name in ("posturesec-db", "posturesec-backend"):
        docs.append(d)
yaml.safe_dump_all(docs, sys.stdout)
EOF
$K -n posturesec wait --for=condition=Ready externalsecret/posturesec-db-secret externalsecret/ghcr-secret --timeout=120s >/dev/null

keys=$($K -n posturesec get secret posturesec-db-secret -o jsonpath='{.data}' | $PY -c 'import json,sys; print(",".join(sorted(json.load(sys.stdin))))' | tr -d '
')
[ "$keys" = "POSTGRES_DB,POSTGRES_PASSWORD,POSTGRES_USER,backend.env" ] || { echo "FAIL db secret keys: $keys"; exit 1; }
got=$($K -n posturesec get secret posturesec-db-secret -o jsonpath='{.data.POSTGRES_PASSWORD}' | base64 -d)
[ "$got" = "$DBPW" ] || { echo "FAIL db password not propagated"; exit 1; }
# backend.env is what the backend mounts as /app/.env (dotenv); compared, never printed.
$K -n posturesec get secret posturesec-db-secret -o jsonpath='{.data.backend\.env}' | base64 -d | grep -qxF "DB_PASSWORD='$DBPW'" \
  || { echo "FAIL backend.env does not carry the remote password"; exit 1; }
echo "PASS posturesec-db-secret: exactly the 3 keys + rendered backend.env, values match the remote secret"

[ "$($K -n posturesec get secret ghcr-secret -o jsonpath='{.type}')" = kubernetes.io/dockerconfigjson ] || { echo "FAIL ghcr type"; exit 1; }
$K -n posturesec get secret ghcr-secret -o jsonpath='{.data.\.dockerconfigjson}' | base64 -d | $PY -c '
import base64, json, sys
tok = sys.argv[1]
a = json.load(sys.stdin)["auths"]["ghcr.io"]
assert a["username"] == "ci-smoke" and a["password"] == tok, "creds"
assert base64.b64decode(a["auth"]).decode() == "ci-smoke:" + tok, "auth field"' "$GHTOKEN"
echo "PASS ghcr-secret: valid dockerconfigjson for ghcr.io (username, password, auth)"

$K -n posturesec rollout status deploy/posturesec-db --timeout=180s >/dev/null
$K -n posturesec rollout status deploy/posturesec-backend --timeout=240s >/dev/null
code=$($K -n posturesec exec deploy/posturesec-backend -- node -e \
  "fetch('http://localhost:5000/api/posts').then(r=>{console.log(r.status)}).catch(()=>console.log(0))")
[ "$code" = 200 ] || { echo "FAIL backend /api/posts -> $code"; exit 1; }
tables=$($K -n posturesec exec deploy/posturesec-db -- psql -U posturesec_user -d posturesec_db -tAc \
  "select count(*) from information_schema.tables where table_name in ('users','posts','comments','sessions')")
[ "$tables" = 4 ] || { echo "FAIL backend did not create its tables ($tables/4)"; exit 1; }
echo "PASS backend: rolled out, connected with the ESO-provided credentials, /api/posts 200, 4/4 tables"

# 3. Fail closed: a missing remote secret must not produce a Secret.
cat <<'EOF' | $K apply -f - >/dev/null
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata: { name: missing-remote, namespace: posturesec }
spec:
  refreshInterval: 1h
  secretStoreRef: { kind: SecretStore, name: aws-secrets-manager }
  target: { name: missing-remote }
  data: [{ secretKey: x, remoteRef: { key: posture/dev/does-not-exist, property: x } }]
EOF
sleep 10
$K -n posturesec get secret missing-remote >/dev/null 2>&1 && { echo "FAIL secret created for a missing remote"; exit 1; }
echo "PASS fail-closed: no Secret materialises for a missing remote key"
echo "ALL PASS"
