#!/usr/bin/env bash
# INC-007: IRSA least-privilege test for the ESO reader role (runbook §9.1).
#
#   bash tests/secrets/inc007_irsa_test.sh [kube-context]          # runs the test pod
#   DRY_RUN=1 bash tests/secrets/inc007_irsa_test.sh [kube-context]  # server-side dry run only
#
# Starts a one-shot pod as ServiceAccount posturesec/posturesec-secrets-reader (IRSA ->
# role posturesec-eks-eso-reader) and runs allowed and denied AWS calls. Only resource
# names and error codes are printed; no secret value is ever requested in the output
# (get-secret-value uses --query Name). The pod is deleted afterwards.
# Why a pod spec and not `kubectl run -i`: stdin attach hangs under Git Bash on Windows.
# HOME=/tmp because the aws-cli image runs as a non-root user without a writable home.
# Requires: kubectl access to the cluster, python (to build the pod JSON).
set -euo pipefail
CTX="${1:-inc007-posturesec-eks}"
K="kubectl --context $CTX"
POD=inc007-irsa-test

read -r -d '' SCRIPT <<'EOS' || true
export AWS_REGION=us-east-1 HOME=/tmp
set +e
r() { out=$("$@" 2>&1); rc=$?; echo "$out" | grep -oE "AccessDeniedException|AccessDenied|ResourceNotFoundException|not authorized[^.]*" | head -1 | sed "s/^/  -> /"; [ $rc = 0 ] && echo "  -> OK"; }
echo "identity: $(aws sts get-caller-identity --query Arn --output text)"
echo "describe posture/dev/database (expect OK):";                 r aws secretsmanager describe-secret --secret-id posture/dev/database --query Name --output text
echo "get-value posture/dev/database (expect OK, value not printed):"; r aws secretsmanager get-secret-value --secret-id posture/dev/database --query Name --output text
echo "list-secrets (expect deny):";                                r aws secretsmanager list-secrets --query 'length(SecretList)'
echo "get-value another secret ARN (expect deny):";                r aws secretsmanager get-secret-value --secret-id arn:aws:secretsmanager:us-east-1:955685857950:secret:posture/dev/other-AbCdEf
echo "put-value posture/dev/ghcr (expect deny):";                  r aws secretsmanager put-secret-value --secret-id posture/dev/ghcr --secret-string x
echo "s3 list buckets (expect deny):";                             r aws s3api list-buckets
echo "iam list roles (expect deny):";                              r aws iam list-roles
EOS

SPEC=$(SCRIPT="$SCRIPT" POD="$POD" python -c '
import json, os
print(json.dumps({"apiVersion": "v1", "kind": "Pod",
  "metadata": {"name": os.environ["POD"], "namespace": "posturesec", "labels": {"purpose": "inc007-irsa-test"}},
  "spec": {"serviceAccountName": "posturesec-secrets-reader", "restartPolicy": "Never",
    "containers": [{"name": "t", "image": "public.ecr.aws/aws-cli/aws-cli:2.17.0",
      "command": ["bash", "-c", os.environ["SCRIPT"]],
      "securityContext": {"allowPrivilegeEscalation": False, "runAsNonRoot": True, "runAsUser": 10001,
        "capabilities": {"drop": ["ALL"]}, "seccompProfile": {"type": "RuntimeDefault"}}}]}}))')  # namespace enforces "restricted"

if [ "${DRY_RUN:-0}" = 1 ]; then
  echo "$SPEC" | $K apply --dry-run=server -f -
  exit 0
fi
echo "$SPEC" | $K apply -f -
trap '$K -n posturesec delete pod "$POD" --wait=false >/dev/null 2>&1 || true' EXIT
$K -n posturesec wait --for=jsonpath='{.status.phase}'=Succeeded "pod/$POD" --timeout=180s
$K -n posturesec logs "$POD"
# Expected: identity assumed-role/posturesec-eks-eso-reader/...; the two database calls -> OK;
# every other call -> AccessDenied / AccessDeniedException.
