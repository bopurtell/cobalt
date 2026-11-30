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
CHECK = {"name": "build", "context": "build", "state": "SUCCESS",
         "status": "COMPLETED", "conclusion": "SUCCESS", "bucket": "pass",
         "workflow": "CI", "link": f"{URL}/actions/runs/501",
         "detailsUrl": f"{URL}/actions/runs/501", "__typename": "CheckRun",
         "startedAt": "2025-01-02T10:00:00Z", "completedAt": "2025-01-02T10:01:00Z"}
PR = {
    "id": "PR_smoke", "number": 42, "title": "Smoke pull request",
    "body": "Deterministic pull request description", "author": USER,
    "state": "OPEN", "isDraft": False, "headRefName": "feature/smoke",
    "baseRefName": "main", "headRefOid": "a" * 40, "url": f"{URL}/pull/42",
    "createdAt": "2025-01-01T10:00:00Z", "updatedAt": "2025-01-02T10:00:00Z",
    "mergedAt": None, "closedAt": None, "mergeable": "MERGEABLE",
    "mergeStateStatus": "CLEAN", "reviewDecision": "APPROVED",
    "additions": 1, "deletions": 1, "changedFiles": 1,
    "labels": [], "assignees": [], "reviewRequests": [], "reviews": [],
    "comments": [], "commits": [], "statusCheckRollup": [CHECK],
    "files": [{"path": "a.txt", "additions": 1, "deletions": 1}],
    "headRepository": {"name": "cobalt-smoke", "nameWithOwner": REPO},
    "headRepositoryOwner": {"login": "octocat"}, "isCrossRepository": False,
}
JOB = {
    "databaseId": 601, "name": "build", "status": "completed",
    "conclusion": "success", "startedAt": "2025-01-02T10:00:00Z",
    "completedAt": "2025-01-02T10:01:00Z", "url": f"{URL}/actions/runs/501/job/601",
    "steps": [{"number": 1, "name": "Compile", "status": "completed",
               "conclusion": "success", "startedAt": "2025-01-02T10:00:00Z",
               "completedAt": "2025-01-02T10:01:00Z"}],
}
RUN = {
    "databaseId": 501, "number": 17, "attempt": 1, "name": "CI",
    "workflowName": "CI", "workflowDatabaseId": 701, "event": "push",
    "displayTitle": "Smoke workflow run", "headBranch": "main", "headSha": "a" * 40,
    "status": "completed", "conclusion": "success", "url": f"{URL}/actions/runs/501",
    "createdAt": "2025-01-02T10:00:00Z", "updatedAt": "2025-01-02T10:01:00Z",
    "startedAt": "2025-01-02T10:00:00Z", "jobs": [JOB],
}
WORKFLOW = {"id": 701, "databaseId": 701, "name": "CI", "path": ".github/workflows/ci.yml",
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
            emit([CHECK])
        else:
            print("build\tpass\t1m\t" + CHECK["link"])
    elif cmd == ("pr", "diff"):
        print("diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n"
              "@@ -1 +1 @@\n-old smoke line\n+new smoke line")
    elif cmd == ("run", "list"):
        emit([RUN, dict(RUN, databaseId=502, number=18,
                        displayTitle="Another smoke run", conclusion="failure")])
    elif cmd == ("run", "view"):
        if "--log" in args or "--log-failed" in args:
            print("build\tCompile\t2025-01-02T10:00:30Z deterministic smoke log")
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
