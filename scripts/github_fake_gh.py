#!/usr/bin/env python3
"""Offline gh fixture. Unknown commands fail closed and every invocation is logged."""
import json
import os
import sys
import time
from pathlib import Path


REPO = "octocat/cobalt-smoke"
URL = f"https://github.com/{REPO}"
USER = {"login": "octocat", "name": "Octo Cat", "is_bot": False}
WORKFLOW_NAME = "Cobalt native CI"


def check(job_id, name, conclusion, bucket):
    return {"name": name, "status": "COMPLETED", "conclusion": conclusion,
            "state": conclusion, "bucket": bucket, "workflow": WORKFLOW_NAME,
            "link": f"{URL}/actions/runs/501/job/{job_id}",
            "detailsUrl": f"{URL}/actions/runs/501/job/{job_id}", "__typename": "CheckRun",
            "startedAt": "2025-01-02T10:00:00Z", "completedAt": "2025-01-02T10:01:00Z"}


CHECKS = [check(601, "native (ubuntu-24.04)", "SUCCESS", "pass"),
          check(602, "native (ubuntu-26.04)", "FAILURE", "fail")]
PR = {
    "id": "PR_smoke", "number": 42, "title": "Smoke pull request",
    "body": "Deterministic pull request description", "author": USER,
    "state": "OPEN", "isDraft": False, "headRefName": "feature/smoke",
    "baseRefName": "main", "headRefOid": "a" * 40, "url": f"{URL}/pull/42",
    "createdAt": "2025-01-01T10:00:00Z", "updatedAt": "2025-01-02T10:00:00Z",
    "mergedAt": None, "closedAt": None, "mergeable": "MERGEABLE",
    "mergeStateStatus": "BLOCKED", "reviewDecision": "APPROVED",
    "additions": 1, "deletions": 1, "changedFiles": 1,
    "labels": [], "assignees": [], "reviewRequests": [], "reviews": [],
    "comments": [], "commits": [], "statusCheckRollup": CHECKS,
    "files": [{"path": "a.txt", "additions": 1, "deletions": 1}],
    "headRepository": {"name": "cobalt-smoke", "nameWithOwner": REPO},
    "headRepositoryOwner": {"login": "octocat"}, "isCrossRepository": False,
}


def job(job_id, name, conclusion, step_conclusions):
    return {
        "databaseId": job_id, "name": name, "status": "completed",
        "conclusion": conclusion, "startedAt": "2025-01-02T10:00:00Z",
        "completedAt": "2025-01-02T10:01:00Z",
        "url": f"{URL}/actions/runs/501/job/{job_id}",
        "steps": [{"number": number, "name": step, "status": "completed",
                   "conclusion": result, "startedAt": "2025-01-02T10:00:00Z",
                   "completedAt": "2025-01-02T10:01:00Z"}
                  for number, (step, result) in enumerate(step_conclusions, 1)],
    }


SETUP_STEPS = [
    ("Set up job", "success"),
    ("Check out the selected revision", "success"),
    ("Prepare the Linux build host", "success"),
    ("Check cache policy and workflow triggers", "success"),
    ("Calculate the toolchain key", "success"),
    ("Restore exact toolchain", "success"),
    ("Provision compiler and third-party dependencies", "skipped"),
    ("Verify restored toolchain", "success"),
    ("Save newly provisioned toolchain", "skipped"),
]
BUILD_STEPS = ["Build and test this checkout", "Package and verify this checkout",
               "Upload verified packages"]
JOBS = [
    job(601, "native (ubuntu-24.04)", "success",
        SETUP_STEPS + [(step, "success") for step in BUILD_STEPS]),
    job(602, "native (ubuntu-26.04)", "failure",
        SETUP_STEPS + list(zip(BUILD_STEPS, ["failure", "skipped", "skipped"]))),
]
RUN = {
    "databaseId": 501, "number": 17, "attempt": 1, "name": WORKFLOW_NAME,
    "workflowName": WORKFLOW_NAME, "workflowDatabaseId": 701, "event": "pull_request",
    "displayTitle": "Smoke workflow run", "headBranch": "main", "headSha": "a" * 40,
    "status": "completed", "conclusion": "failure", "url": f"{URL}/actions/runs/501",
    "createdAt": "2025-01-02T10:00:00Z", "updatedAt": "2025-01-02T10:01:00Z",
    "startedAt": "2025-01-02T10:00:00Z", "jobs": JOBS,
}
WORKFLOW = {"id": 701, "databaseId": 701, "name": WORKFLOW_NAME, "path": ".github/workflows/ci.yml",
            "state": "active"}


def emit(value):
    print(json.dumps(value))


def fail(message, status=1):
    print(message, file=sys.stderr)
    sys.exit(status)


def main():
    args = sys.argv[1:]
    root = Path(os.environ["COBALT_FAKE_GH_STATE"])
    with (root / "calls.jsonl").open("a") as log:
        print(json.dumps(args), file=log)
    mode = (root / "mode").read_text().strip()
    if args == ["--version"]:
        print("gh version 2.70.0 (2025-01-01)")
        return
    if mode == "auth":
        fail("To get started with GitHub CLI, please run: gh auth login", 4)
    if mode == "error":
        fail("HTTP 503: Smoke service unavailable (api.github.com)")
    if mode == "slow":
        time.sleep(4)
    # gh accepts --repo/-R globally on many commands.
    for flag in ("--repo", "-R", "--hostname"):
        if flag in args:
            i = args.index(flag)
            del args[i:i + 2]
    args = [arg for arg in args if not arg.startswith(("--repo=", "--hostname="))]
    cmd = tuple(args[:2])
    if cmd == ("auth", "status"):
        print("Logged in to github.com account octocat (keyring)", file=sys.stderr)
    elif cmd == ("repo", "view"):
        emit({"nameWithOwner": REPO, "name": "cobalt-smoke", "owner": USER,
              "url": URL, "defaultBranchRef": {"name": "main"},
              "viewerPermission": "WRITE", "isPrivate": False})
    elif cmd == ("pr", "list"):
        emit([PR, dict(PR, number=43, title="Another smoke PR", isDraft=True)])
    elif cmd == ("pr", "view"):
        emit(PR if "43" not in args else dict(PR, number=43, title="Another smoke PR"))
    elif cmd == ("pr", "checks"):
        if "--json" in args:
            emit(CHECKS)
        else:
            for item in CHECKS:
                print(f"{item['name']}\t{item['bucket']}\t1m\t{item['link']}")
        sys.exit(1)
    elif cmd == ("pr", "diff"):
        print("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n"
              "@@ -1 +1 @@\n-old smoke line\n+new smoke line")
    elif cmd == ("run", "list"):
        emit([RUN, dict(RUN, databaseId=502, number=18,
                        displayTitle="Another smoke run", conclusion="failure")])
    elif cmd == ("run", "view"):
        if "--log" in args or "--log-failed" in args:
            selected = JOBS
            if "--job" in args:
                job_id = args[args.index("--job") + 1]
                selected = [item for item in JOBS if str(item["databaseId"]) == job_id]
                if not selected:
                    fail(f"Unexpected fake job id: {job_id}", 2)
            for item in selected:
                if "--log-failed" not in args or item["conclusion"] == "failure":
                    print(f"{item['name']}\tBuild and test this checkout\t"
                          f"2025-01-02T10:00:30Z deterministic smoke log {item['databaseId']}")
        else:
            emit(RUN)
    elif cmd == ("workflow", "list"):
        emit([WORKFLOW])
    elif cmd == ("workflow", "view"):
        emit(WORKFLOW)
    elif cmd in {("workflow", "run"), ("run", "rerun"), ("run", "cancel"),
                 ("pr", "review"), ("pr", "comment"), ("pr", "merge"),
                 ("pr", "close"), ("pr", "reopen"), ("pr", "ready"),
                 ("pr", "create"), ("pr", "edit"), ("pr", "checkout"),
                 ("api", "--method")}:
        if cmd == ("workflow", "run") and "--json" in args:
            (root / "dispatch-input.json").write_text(sys.stdin.read())
        with (root / "mutations.jsonl").open("a") as log:
            print(json.dumps(sys.argv[1:]), file=log)
        print("Smoke mutation accepted")
    else:
        fail(f"Unexpected fake gh invocation: {args!r}", 2)


if __name__ == "__main__":
    main()
