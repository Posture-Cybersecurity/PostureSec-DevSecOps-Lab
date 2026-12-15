#!/usr/bin/env python3
"""INC-007: prove a runtime credential is absent from places it must never be (runbook §9.3).

    python -I tests/secrets/inc007_credential_sweep.py --secret database [--extra-glob PATTERN ...]
    python -I tests/secrets/inc007_credential_sweep.py --secret ghcr     [--extra-glob PATTERN ...]

Run from the worktree root with AWS_PROFILE/AWS_REGION set (needs secretsmanager:GetSecretValue
on the secret, cloudtrail:LookupEvents, the Terraform backend, and kubectl access).

The value is read once into memory and compared with `in`. Only FOUND / not found is printed
per source. Never printed: the value, its length, a hash, a prefix or any encoded form.
A positive control checks that the matcher works (the ESO-synced Kubernetes Secret must equal
the Secrets Manager value); without MATCH the sweep proves nothing.
--extra-glob adds local files (for example agent transcripts or a scratch directory).
"""
import argparse
import base64
import glob
import json
import os
import subprocess as sp
import sys

KUBE = ["kubectl", "--context", os.environ.get("INC007_KUBE_CONTEXT", "inc007-posturesec-eks")]


def run(cmd, **kw):
    r = sp.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", **kw)
    return r.stdout + r.stderr


def secret_json(secret_id):
    out = run(["aws", "secretsmanager", "get-secret-value", "--secret-id", secret_id,
               "--query", "SecretString", "--output", "json"])
    return json.loads(json.loads(out))


def read_files(patterns):
    parts = []
    for pat in patterns:
        for f in glob.glob(pat, recursive=True):
            if os.path.isfile(f) and os.path.getsize(f) < 200_000_000:
                with open(f, encoding="utf-8", errors="replace") as fh:
                    parts.append(fh.read())
    return "".join(parts)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--secret", choices=["database", "ghcr"], required=True)
    ap.add_argument("--extra-glob", action="append", default=[])
    a = ap.parse_args()

    if a.secret == "database":
        v = secret_json("posture/dev/database")["POSTGRES_PASSWORD"]
        raw = run(KUBE + ["-n", "posturesec", "get", "secret", "posturesec-db-secret",
                          "-o", "jsonpath={.data.POSTGRES_PASSWORD}"])
        k8s_value = base64.b64decode(raw).decode() if raw.strip() else ""
        event = "PutSecretValue"
    else:
        v = secret_json("posture/dev/ghcr")["token"]
        raw = run(KUBE + ["-n", "posturesec", "get", "secret", "ghcr-secret",
                          "-o", "jsonpath={.data.\\.dockerconfigjson}"])
        k8s_value = (json.loads(base64.b64decode(raw))["auths"]["ghcr.io"]["password"]
                     if raw.strip() else "")
        event = "PutSecretValue"

    if not v:
        sys.exit("secret value is empty; nothing to sweep")
    print("positive control (ESO-synced k8s Secret equals Secrets Manager):",
          "MATCH" if k8s_value == v else "MISMATCH")
    del k8s_value

    sources = {
        "terraform state (S3 backend)": lambda: run(["terraform", "state", "pull"], cwd="terraform"),
        "git: tracked files at HEAD": lambda: run(["git", "grep", "-I", "-c", "-F", v, "HEAD"]),
        "git: history of all local refs": lambda: run(["git", "log", "-p", "--all", "--no-color", "-S", v, "--oneline"]),
        "k8s objects except Secrets (all namespaces)": lambda: run(KUBE + ["get", "deploy,sts,ds,pod,cm,svc,externalsecret,secretstore,application", "-A", "-o", "yaml"]),
        "logs: posturesec namespace (all pods)": lambda: "".join(run(KUBE + ["-n", "posturesec", "logs", p, "--all-containers"]) for p in run(KUBE + ["-n", "posturesec", "get", "pods", "-o", "name"]).split()),
        "logs: external-secrets controller": lambda: run(KUBE + ["-n", "external-secrets", "logs", "deploy/external-secrets"]),
        "logs: argocd repo-server + app-controller": lambda: run(KUBE + ["-n", "argocd", "logs", "deploy/argocd-repo-server"]) + run(KUBE + ["-n", "argocd", "logs", "statefulset/argocd-application-controller"]),
        f"CloudTrail {event} events (90 days)": lambda: run(["aws", "cloudtrail", "lookup-events", "--lookup-attributes", f"AttributeKey=EventName,AttributeValue={event}", "--max-results", "50", "--output", "json"]),
        "docs/ and evidence files": lambda: read_files(["docs/**/*"]),
        "leftover temp files inc007-*": lambda: read_files([os.path.join(os.environ.get("TEMP", "/tmp"), "inc007-*")]),
    }
    for pat in a.extra_glob:
        sources[f"extra: {pat}"] = (lambda p=pat: read_files([p]))

    for name, f in sources.items():
        try:
            print(f"{'FOUND' if v in f() else 'not found':10} {name}")
        except Exception as e:  # report the failure type only, never the content
            print(f"ERROR      {name}: {type(e).__name__}")
    del v
    return 0


if __name__ == "__main__":
    sys.exit(main())
