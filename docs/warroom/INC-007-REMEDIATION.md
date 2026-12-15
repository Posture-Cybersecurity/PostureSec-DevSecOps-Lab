# INC-007 — Remediation record: "the green pipeline that shipped a vulnerability"

Branch `warroom/inc-007-green-pipeline` · base `dev` @ `73922b0` · remediated 2026-12-02

## What happened

Run `46114956726` on `08e6d9f` finished **green** while `npm audit` reported HIGH/CRITICAL
advisories: the `sca` job carried `continue-on-error: true`, so its failure was swallowed,
`security-gates` saw "success", and the CI bot committed `7f112c3`, pointing
`k8s/posturesec.yaml` at the image from that build. Students then removed the flag on
other jobs but chained every gate serially (`needs:` lint → dockerfile-lint → sca → …),
so one red gate skipped every gate after it. The `sca` flag was still active (with
`needs: Dockerfile-lint`, mis-cased). Run `46730739504` on `e6eeae1` shows the real
state underneath: SCA red on both apps, Checkov red, everything after them skipped.

## Remediation inventory

| Area | Failure before | Root cause | Fix | Verification (local, this tree) |
|---|---|---|---|---|
| Gate enforcement | `sca` fail-open; INC-007 shipped a vulnerable build | `continue-on-error: true` on a gate job | Removed. `tests/pipeline/check_pipeline_policy.py` now rejects `continue-on-error`, `\|\| true`, `set +e`, any soft-fail, and `\| tee` without `set -o pipefail` (2026-12-08: the report-only exemption was removed) | Policy PASS; the original INC-007 workflow is rejected with 50 violations, including `sca: job-level continue-on-error` |
| Gate topology | One red gate skipped all later gates; `needs: Dockerfile-lint` broken | Serial `needs` chain | Every gate is independent; `security-gates` runs `if: always()` and fails unless **every** gate result is `success` (a skipped required check would otherwise count as passed) | Self-test: "serial chain", "gate dropped" and "aggregator skippable" are each caught |
| SCA backend | 11 vulns (6 high, 2 critical: proxy-addr, cross-spawn, path-to-regexp, …) | Stale lockfile | `npm audit fix` (in-range, non-breaking) | `npm audit --audit-level=high` exit 0 (1 moderate `qs` left, below the gate); Jest 22/22 against Postgres 16 |
| SCA frontend | 18 vulns (10 high, 1 critical: axios, cross-spawn, …) | Stale lockfile; `react-router-dom` 6 and `vite` 5 are in vulnerable ranges with no in-major fix | `npm audit fix`, then `react-router-dom` ^7.18.7 (same imports, still exported in v7) and `vite` ^7.3.8 (`@vitejs/plugin-react` 4 supports it) | `found 0 vulnerabilities`; ESLint 0 errors; `vite build` OK; served through nginx → 200 |
| IaC (Terraform) | Checkov 20 passed / 3 failed | CKV_TF_1 ×2: registry modules on floating ranges. CKV_AWS_394 (new check): AZ data source open to new zones. Action pulled *latest* Checkov, so new checks broke CI without a diff | Modules pinned by commit SHA to the versions they last resolved to (vpc v5.21.0 `7c1f791e…`, eks v20.37.2 `8a0efdbb…`); AZs allow-listed by `zone-name` (`<region>a/b/c`, same zones as before); Checkov pinned to `bridgecrew/checkov:3.3.29` | Checkov 23 passed / 0 failed; `terraform init -backend=false && terraform validate` → valid. **Nothing applied to AWS** |
| Image scan (Trivy) | Never ran on the current branch (skipped behind SCA); fails on the old base images | `node:20-alpine` is EOL (Alpine 3.23.4, unpatched openssl/musl/zlib) and ships the npm CLI (`tar`, `cross-spawn`, `sigstore`, …); `nginx:1.27-alpine` is an EOL line on Alpine 3.21.3 (brotli/openssl CRITICAL) | Node 24 LTS for build + runtime; runtime stage runs `apk upgrade` and **removes npm/npx/corepack/yarn** (the app only runs `node`); `nginx:1.30-alpine` + `apk upgrade`; `dumb-init` re-pinned to the Alpine 3.24 build `1.2.5-r4`; `npm ci --omit=dev` | Trivy 0.76.2 `--severity CRITICAL,HIGH --ignore-unfixed --exit-code 1`: backend exit 0, frontend exit 0. Hadolint 2.12 (threshold warning): both exit 0. Smoke test: nginx 1.30.8 → `/` 200, `/api/health` via nginx 200, backend `appuser`, npm absent |
| Tests | No test job in CI | Not wired | `test` gate: Jest against a job-local `postgres:16-alpine` service (trust auth, so no password literal in the repo) | 22/22 locally against the same image |
| SBOM | Only on publish (buildx attestation) | No PR-time SBOM | CycloneDX SBOM per image from Trivy, uploaded on every run; buildx SBOM + provenance kept on publish | Generated in `image-scan` (CI-only; not run locally) |
| Workflow validation | None | No lint of the pipeline itself | `pipeline-policy` gate: actionlint 1.7.7 + policy check + self-test (19 seeded defects since 2026-12-08: + soft-fail on the K8s gate, K8s scan removed, pipefail dropped) | actionlint exit 0; policy PASS; 19/19 seeded defects caught |
| Supply chain (Actions) | All actions on floating tags | Not pinned | Every `uses:` pinned to a full commit SHA (tag in a comment); policy enforces it | Policy PASS; "unpinned action tag" seed caught |
| Credentials in jobs | `checkout` persisted the token in every job | Default `persist-credentials: true` | `persist-credentials: false` everywhere except `update-manifest` (it must push); policy enforces it | Self-test "checkout keeps credentials" caught |
| Trigger / path split | Publish + bot ran on **any** branch push (`branches: ["**"]`) | `if: github.event_name == 'push'` only | Validation: PRs to `dev` + any branch push. Delivery (`build-push`, `update-manifest`): only `push` to `refs/heads/dev` **and** the upstream job succeeded | Self-test "publish on any push" / "bot runs on pull_request" caught |
| Image tags | `sha` short tag, `branch` and `latest`, which are mutable | metadata-action defaults | One tag only: the **full commit SHA**. Digest read from the build, re-read from the registry, and must match | CI-only (needs GHCR) |
| CI bot | Wrote a short-SHA tag; pushed with `git push` to whatever ref; continue-on-error had been on | Trusted the tag, no verification, no serialisation | Pins `image:<repo>:<sha>@sha256:<digest>`; fails unless the commit is on `dev`, the ref matches this run's SHA, and the registry serves the image; job-level `concurrency: gitops-manifest-dev`; fast-forward-only push (fails rather than clobber); then re-reads `origin/dev` to prove the pin landed | CI-only. **Blocked by the ruleset, see below** |
| Concurrency | None | — | Per-ref workflow group; PR/feature runs cancel superseded runs, `dev` runs queue | actionlint OK |
| Cache safety | — | — | GHA cache is ref-scoped: PR caches are invisible to `dev`, so a PR cannot poison the delivery build. The `dev` run rebuilds from its own scanned cache | Design (GitHub cache isolation) |
| Secret scan | Full-history gitleaks red | 4 **real** historical leaks in commits `01b103f`, `b03545b`, `592eb66` (Postgres password, its base64 quoted in slides, old jerney Secret). All already removed from the tree; still in history | Scan scoped to history reachable from the commit under test (what is merged), not unrelated branches. **2026-12-08: owner-approved `.gitleaksignore`** with exactly these 4 fingerprints plus 1 false positive (S-1..S-5, register below) | gitleaks 8.30.1, CI's exact command, clean clone: 132 commits, **no leaks, exit 0**; positive control (planted token in a new commit) → exit 1 |
| K8s manifests (Checkov) | 31 findings, report-only | Hardening backlog (seccomp, read-only FS, UIDs, digests, secrets as env, …) | **2026-12-08: all 31 fixed in `k8s/posturesec.yaml`, none skipped, and the scan is now a gate** (no `--soft-fail`, `pipefail`). UID/GID 10001, seccomp RuntimeDefault, read-only root FS with emptyDirs where needed, drop ALL, requests/limits incl. the init container, images by digest, DB credentials as files (`POSTGRES_*_FILE`; backend `/app/.env` from the ESO-rendered `backend.env` key), postgres `startupProbe`, frontend NetworkPolicy | Checkov 3.3.29: 272 passed / 0 failed. Runtime on kind under the **restricted** Pod Security Standard: all pods ready, `id` = 10001, root FS read-only, backend → DB query OK, PGDATA 0700 after a DB restart (`evidence/inc-007-k8s-hardening-kind-2026-12-08.txt`). Not tested on EKS (destroyed) |
| IaC (Terraform, secrets branch) | Checkov 8 failed (CloudTrail SNS / CloudWatch Logs / access logging / notifications, S3 replication, secret rotation, GuardDuty org) | Introduced with the INC-007 secrets and CloudTrail code | **2026-12-08:** 4 fixed in code: trail → KMS-encrypted SNS topic and CloudWatch Logs (boundary-limited role), EventBridge notifications, server access logging into a new private access-log bucket. 4 owner-approved exceptions E-1..E-4 (register below). `deploy/iam/deployer-policy.json` updated to match (file only). **Nothing applied** | Checkov 3.3.29: 207 passed / 0 failed / 6 skipped (E-1..E-4); `terraform validate` valid |
| License gate | Does not exist | — | Not added (no policy defined) | NOT_APPLICABLE until an allowed-license policy exists |

## Verification status

| Scenario | Result | Evidence |
|---|---|---|
| Lint (both), Jest 22/22, `vite build` | PASS (local) | this tree |
| npm audit high/critical, both apps | PASS (local) | exit 0 / `found 0 vulnerabilities` |
| Checkov Terraform; `terraform validate` | PASS (local) | 23/0; valid |
| Hadolint, Trivy, container smoke test | PASS (local) | exit 0 ×4; HTTP 200 |
| actionlint, pipeline policy, 16 seeded defects rejected | PASS (local) | exit 0 |
| Original INC-007 workflow rejected by the policy | PASS (negative test) | 50 violations |
| Secret scan (full reachable history) | PASS (local, 2026-12-08) | 5 owner-approved fingerprints ignored; positive control fails as it should |
| Checkov Kubernetes as a gate; hardened manifests on kind (restricted PSS) | PASS (local, 2026-12-08) | 272/0; kind evidence file |
| Checkov Terraform on the secrets branch | PASS (local, 2026-12-08) | 207/0, 6 skipped = exceptions E-1..E-4 |
| Same gates on GitHub (branch push) | PASS ×7, FAIL ×1 | run `46907847617` on `a58d1fd`: lint ×2, test, dockerfile-lint ×2, sca ×2, iac-scan, image-scan ×2, pipeline-policy **success**; secret-scan **failure** (114 commits, 4 leaks: the same 4) |
| Failing gate blocks publish + bot on GitHub | PASS | same run: `Security gates passed` → failure ("Gates not successful: secret-scan"); `Build & Push` and `CI bot` **skipped** |
| Same gates on a PR → `dev` | NOT_TESTED | owner raises the PR |
| PR run cannot publish or update the manifest | NOT_TESTED on GitHub | enforced structurally (`if:` + policy), not yet observed on a PR |
| Post-merge publish → digest verify → bot pins `dev` | NOT_TESTED | needs a merge to `dev` + blockers 1–2 |

Local runs are evidence that the fixes work. They are **not** the GitHub end-to-end proof
the acceptance criteria require.

## Blockers: owner actions (not something CI or this branch can do)

1. **Secret-scan history: gate unblocked 2026-12-08, rotation still open.** The owner accepted the
   four exact historical findings as exceptions S-2..S-5 (`.gitleaksignore`, register below) instead of
   rewriting history. No deployed system uses that password: the EKS lab used a generated one and is
   destroyed. **Still open (owner):** `dev`/`main` carry it as a local default; rotate or replace it
   there (DSO-705 runbook).
2. **`dev` ruleset `21924701`** has *pull_request* (1 approval) and *restrict updates* rules, so the
   bot's `GITHUB_TOKEN` push to `dev` will be rejected. The owner must either give the bot a
   bypass (preferably a dedicated GitHub App, not a PAT) or choose a bot-opens-a-PR flow.
3. **Required status check** on `dev` is only `IaC Security Scan`. Change it to
   **`Security gates passed`**, the single fail-closed verdict.

## Exception register (owner-approved 2026-12-08)

Each exception covers one check on named resources or one exact gitleaks fingerprint. A new
finding of the same kind anywhere else still fails its gate. Review them when the trigger changes.

| ID | Gate | Check / fingerprint | Scope | Why it cannot be fixed here | Review when |
|---|---|---|---|---|---|
| E-1 | IaC | CKV_AWS_144 (S3 cross-region replication) | `aws_s3_bucket.trail`, `aws_s3_bucket.access_logs` | Single-region lab; the owner chose no second region (a replica was possible in code, ~$1/month for its KMS key) | The lab gets a DR requirement |
| E-2 | IaC | CKV_AWS_145 (S3 default KMS encryption) | `aws_s3_bucket.access_logs` | AWS supports only SSE-S3 on server-access-log target buckets | AWS supports SSE-KMS for log targets |
| E-3 | IaC | CKV2_AWS_57 (Secrets Manager rotation) | `aws_secretsmanager_secret.runtime` (database, ghcr) | GitHub has no API to mint PATs; DB rotation needs a VPC Lambda that can reach Postgres in the cluster. Rotation stays manual (runbook §5) | GHCR moves to a GitHub App, or the DB moves to RDS |
| E-4 | IaC | CKV2_AWS_3 (GuardDuty for the organization) | `aws_guardduty_detector.this` | The account is not in an AWS Organization; the regional detector is enabled | The account joins an Organization |
| S-1 | Secret scan | `97b9cb23…:docs/warroom/evidence/inc-007-teardown-2026-12-03-record.txt:generic-api-key:68` | that line | False positive: a KMS key ID, not a secret | — |
| S-2..S-5 | Secret scan | `b03545b2…:SPRINT-7-SLIDES.md:generic-api-key:61`, `01b103fc…:k8s/posturesec.yaml:generic-api-key:32`, `592eb66b…:k8s/jerney.yaml:kubernetes-secret-yaml:23`, `592eb66b…:k8s/jerney.yaml:generic-api-key:32` | those history lines | Real historical leak of the old lab DB password; history is not rewritten | After rotation on `dev`/`main` (blocker 1) |

Where they live: `#checkov:skip=<ID>:Owner-approved exception E-n …` inside each resource, and `.gitleaksignore`.

## Reproduce locally

```bash
python3 tests/pipeline/check_pipeline_policy.py --self-test .github/workflows/ci-cd.yml
docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:1.7.7
(cd backend && npm audit --audit-level=high); (cd frontend && npm audit --audit-level=high)
docker run --rm -v "$PWD/terraform:/tf" bridgecrew/checkov:3.3.29 -d /tf --framework terraform --skip-check CKV_AWS_39,CKV_AWS_58
docker run --rm -v "$PWD/k8s:/k8s" bridgecrew/checkov:3.3.29 -d /k8s --framework kubernetes
# on a clean clone (a worktree's .git pointer breaks the container mount):
docker run --rm -v "$PWD:/repo" ghcr.io/gitleaks/gitleaks:v8.30.1 detect --source /repo --config /repo/.gitleaks.toml \
  --log-opts="$(git rev-parse HEAD)" --redact --exit-code 1
docker build -t ps-backend ./backend && docker run --rm -v /var/run/docker.sock:/var/run/docker.sock \
  aquasec/trivy:0.76.2 image --severity CRITICAL,HIGH --ignore-unfixed --exit-code 1 ps-backend
```
