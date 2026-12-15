#!/usr/bin/env python3
"""INC-007: write a NEW random lab database credential to posture/dev/database.

    AWS_PROFILE=<admin-profile> python deploy/secrets/put_database_secret.py [--if-empty]

The value is generated here, written to an owner-only temp file, handed to the
AWS CLI as file://<path> (never on the command line), and the file is removed.
Nothing about the value (not even its length) is printed. --if-empty refuses to
overwrite a secret that already has a value: Postgres only reads POSTGRES_PASSWORD
at initdb, so a rotation also needs `ALTER USER` (see the INC-007 runbook).
"""
import json
import os
import secrets
import subprocess
import sys
import tempfile

SECRET_ID = "posture/dev/database"
REGION = "us-east-1"


def aws(*args):
    return subprocess.run(["aws", *args, "--region", REGION], capture_output=True, text=True)


def main(argv):
    r = aws("secretsmanager", "describe-secret", "--secret-id", SECRET_ID,
            "--query", "{deleted: DeletedDate, stages: VersionIdsToStages}", "--output", "json")
    if r.returncode != 0:
        sys.exit(f"describe-secret failed (has `terraform apply` created the secret?): {r.stderr.strip()}")
    meta = json.loads(r.stdout or "{}")
    if meta.get("deleted"):
        # A deleted secret keeps its last version during the recovery window, so it would
        # look "not empty". Refuse instead: the fix is to wait, then terraform apply.
        sys.exit(f"{SECRET_ID} is scheduled for deletion (deleted {meta['deleted']}; the name is "
                 "released 7 days later). Nothing written. Wait for the window, run terraform apply, then re-run.")
    if "--if-empty" in argv:
        if meta.get("stages"):
            print(f"{SECRET_ID} already has a value; not overwriting.")
            return 0

    payload = json.dumps({
        "POSTGRES_USER": "posturesec_user",
        "POSTGRES_PASSWORD": secrets.token_urlsafe(32),
        "POSTGRES_DB": "posturesec_db",
    })
    fd, path = tempfile.mkstemp(prefix="inc007-db-", suffix=".json")
    try:
        os.chmod(path, 0o600)
        with os.fdopen(fd, "w") as fh:
            fh.write(payload)
        del payload
        r = aws("secretsmanager", "put-secret-value", "--secret-id", SECRET_ID,
                "--secret-string", f"file://{path}", "--query", "VersionStages", "--output", "text")
    finally:
        os.remove(path)
    if r.returncode != 0:
        sys.exit(f"put-secret-value failed: {r.stderr.strip()}")
    print(f"{SECRET_ID}: new version stored ({r.stdout.strip()}); value not displayed.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
