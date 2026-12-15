#!/usr/bin/env python3
"""INC-007 regression guard: the CI/CD pipeline must enforce, not just run.

    python3 check_pipeline_policy.py <workflow.yml>              # exit 1 on any violation
    python3 check_pipeline_policy.py --self-test <workflow.yml>  # seeded defects MUST be caught

INC-007 was a green pipeline that shipped a vulnerable image: one gate carried
`continue-on-error`, so its failure was swallowed and the CI bot deployed the
build. Each rule below closes one way that can happen again; --self-test seeds
each defect into a copy of the real workflow and fails if the checker misses it.
"""
import copy
import re
import sys

import yaml

GATES = {"lint", "test", "dockerfile-lint", "sca", "iac-scan", "image-scan",
         "secret-scan", "pipeline-policy"}
ALLOWED_WRITES = {  # job -> the only write scopes it may hold
    "build-push": {"packages"},
    "update-manifest": {"contents"},
    "pr-summary": {"pull-requests"},
}
PINNED = re.compile(r"^[\w.-]+/[\w./-]+@[0-9a-f]{40}$")
FAIL_OPEN = re.compile(r"\|\|\s*(true|:)\b|\bset \+e\b")
SOFT_FAIL = re.compile(r"--soft-fail\b|soft_fail")
DEV_PUSH = ("github.event_name == 'push'", "github.ref == 'refs/heads/dev'")


def _needs(job):
    n = job.get("needs", [])
    return {n} if isinstance(n, str) else set(n)


def _writes(perms):
    if perms in ("write-all",):
        return {"*"}
    if not isinstance(perms, dict):
        return set()
    return {k for k, v in perms.items() if v == "write"}


def check(wf):
    v = []
    triggers = wf.get("on", wf.get(True)) or {}
    for bad in ("pull_request_target", "workflow_run"):
        if bad in triggers:
            v.append(f"trigger `{bad}` runs untrusted code with privileges")
    if wf.get("permissions") != {"contents": "read"}:
        v.append("top-level permissions must be exactly {contents: read}")

    jobs = wf.get("jobs", {})
    missing = (GATES | {"security-gates", "build-push", "update-manifest"}) - set(jobs)
    if missing:
        v.append(f"missing jobs: {sorted(missing)}")
    jobs = {**{m: {} for m in missing}, **jobs}  # keep checking: report every defect

    for name, job in jobs.items():
        if "continue-on-error" in job:
            v.append(f"{name}: job-level continue-on-error (fail-open)")
        extra = _writes(job.get("permissions")) - ALLOWED_WRITES.get(name, set())
        if extra:
            v.append(f"{name}: unexpected write permissions {sorted(extra)}")
        for i, step in enumerate(job.get("steps", [])):
            where = f"{name}.steps[{i}] ({step.get('name') or step.get('uses')})"
            if "continue-on-error" in step:
                v.append(f"{where}: step-level continue-on-error (fail-open)")
            run = step.get("run", "") or ""
            if FAIL_OPEN.search(run):
                v.append(f"{where}: fail-open shell (`|| true` / `set +e`)")
            body = run + str(step.get("with", ""))
            if SOFT_FAIL.search(body):
                v.append(f"{where}: soft-fail (a scan that cannot fail is not a gate)")
            if re.search(r"\|\s*tee\b", run) and "set -o pipefail" not in run:
                v.append(f"{where}: `| tee` without `set -o pipefail` hides the scanner's exit code")
            uses = step.get("uses")
            if uses and not uses.startswith(("./", "docker://")) and not PINNED.match(uses):
                v.append(f"{where}: action not pinned to a full commit SHA: {uses}")
            if uses and uses.startswith("actions/checkout@"):
                if name == "pr-summary":
                    v.append(f"{where}: pr-summary must never check out PR code")
                elif name != "update-manifest" and (step.get("with") or {}).get("persist-credentials") is not False:
                    v.append(f"{where}: checkout must set persist-credentials: false")

    for fw in ("terraform", "kubernetes"):
        if not any(f"--framework {fw}" in (s.get("run") or "") for s in jobs["iac-scan"].get("steps", [])):
            v.append(f"iac-scan: no Checkov gate for {fw}")

    for g in GATES:
        if _needs(jobs[g]):
            v.append(f"{g}: gates must be independent (has needs: {sorted(_needs(jobs[g]))})")
    sg = jobs["security-gates"]
    if _needs(sg) != GATES:
        v.append(f"security-gates.needs must be exactly the gates; diff={sorted(_needs(sg) ^ GATES)}")
    if "always()" not in str(sg.get("if", "")):
        v.append("security-gates must run with if: always() so it cannot be skipped into a pass")
    if '!= "success"' not in str(sg.get("steps", "")):
        v.append("security-gates must fail unless every needed gate result is success")

    for job, dep in (("build-push", "security-gates"), ("update-manifest", "build-push")):
        if _needs(jobs[job]) != {dep}:
            v.append(f"{job} must need exactly [{dep}]")
        cond = str(jobs[job].get("if", ""))
        if not all(c in cond for c in DEV_PUSH) or f"needs.{dep}.result == 'success'" not in cond:
            v.append(f"{job}: must run only on push to refs/heads/dev after {dep} succeeded")
    return v


def mutations(wf):
    """(description, mutate-fn) pairs; each seeds one real-world regression."""
    def m(fn):
        def apply():
            w = copy.deepcopy(wf)
            fn(w)
            return w
        return apply
    j = lambda w: w["jobs"]  # noqa: E731
    return [
        ("INC-007 seed: continue-on-error on sca", m(lambda w: j(w)["sca"].__setitem__("continue-on-error", True))),
        ("step-level continue-on-error", m(lambda w: j(w)["image-scan"]["steps"][3].__setitem__("continue-on-error", True))),
        ("`|| true` on the Checkov gate", m(lambda w: j(w)["iac-scan"]["steps"][1].__setitem__("run", j(w)["iac-scan"]["steps"][1]["run"] + " || true"))),
        ("soft-fail on the Terraform gate", m(lambda w: j(w)["iac-scan"]["steps"][1].__setitem__("run", j(w)["iac-scan"]["steps"][1]["run"] + " --soft-fail"))),
        ("soft-fail on the Kubernetes gate", m(lambda w: j(w)["iac-scan"]["steps"][2].__setitem__("run", j(w)["iac-scan"]["steps"][2]["run"] + " --soft-fail"))),
        ("Kubernetes scan removed", m(lambda w: j(w)["iac-scan"]["steps"].pop(2))),
        ("pipefail dropped before `| tee`", m(lambda w: j(w)["iac-scan"]["steps"][2].__setitem__("run", j(w)["iac-scan"]["steps"][2]["run"].replace("set -o pipefail", "")))),
        ("serial gate chain (sca needs dockerfile-lint)", m(lambda w: j(w)["sca"].__setitem__("needs", "dockerfile-lint"))),
        ("gate dropped from the aggregator", m(lambda w: j(w)["security-gates"].__setitem__("needs", sorted(GATES - {"sca"})))),
        ("aggregator can be skipped into a pass", m(lambda w: j(w)["security-gates"].pop("if"))),
        ("publish on any push (not dev-only)", m(lambda w: j(w)["build-push"].__setitem__("if", "github.event_name == 'push'"))),
        ("bot bypasses the publish step", m(lambda w: j(w)["update-manifest"].__setitem__("needs", "security-gates"))),
        ("bot runs on pull_request", m(lambda w: j(w)["update-manifest"].__setitem__("if", "always()"))),
        ("unpinned action tag", m(lambda w: j(w)["lint"]["steps"][0].__setitem__("uses", "actions/checkout@v4"))),
        ("checkout keeps credentials", m(lambda w: j(w)["lint"]["steps"][0].pop("with"))),
        ("pr-summary checks out PR code", m(lambda w: j(w)["pr-summary"]["steps"].insert(0, {"uses": "actions/checkout@" + "0" * 40}))),
        ("pull_request_target trigger", m(lambda w: (w.get("on") or w[True]).__setitem__("pull_request_target", {}))),
        ("write-all at top level", m(lambda w: w.__setitem__("permissions", "write-all"))),
        ("gate job gains contents: write", m(lambda w: j(w)["sca"].__setitem__("permissions", {"contents": "write"}))),
    ]


def main(argv):
    self_test = "--self-test" in argv
    paths = [a for a in argv if not a.startswith("--")]
    if len(paths) != 1:
        print(__doc__)
        return 2
    with open(paths[0], encoding="utf-8") as fh:
        wf = yaml.safe_load(fh)

    base = check(wf)
    if base:
        print("FAIL: pipeline policy violations:")
        for x in base:
            print("  -", x)
        return 1
    if not self_test:
        print(f"PASS: {paths[0]} satisfies the pipeline policy")
        return 0

    missed = 0
    for desc, build in mutations(wf):
        found = check(build())
        print(f"  {'caught' if found else 'MISSED'}: {desc}" + (f"  -> {found[0]}" if found else ""))
        missed += not found
    if missed:
        print(f"FAIL: self-test missed {missed} seeded defect(s)")
        return 1
    print("PASS: every seeded defect was rejected")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
