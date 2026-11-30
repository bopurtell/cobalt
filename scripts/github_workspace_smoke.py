#!/usr/bin/env python3
"""Exercise native GitHub workspaces in the actual Cobalt terminal.

Run: python3 scripts/github_workspace_smoke.py [path/to/cobalt.exe]
All gh invocations go to an offline fixture. Git is initialized without commits
and transport is disabled. Captured ANSI screens and gh calls survive failures.
"""
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from vcs_smoke import Abort, Smoke, SESSION, WIDTH, HEIGHT

SCRIPTS = Path(__file__).resolve().parent


def calls(state):
    log = state / "calls.jsonl"
    return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []


def invoked(state, command):
    return any(any(args[i:i + len(command)] == command for i in range(len(args)))
               for args in calls(state))


def launch(s, fixture, mode):
    s.repo.mkdir(parents=True)
    home = s.work / "home"
    home.mkdir()
    state = s.work / "state"
    state.mkdir()
    (state / "mode").write_text(mode)
    fake_bin = s.work / "bin"
    fake_bin.mkdir()
    shutil.copyfile(fixture, fake_bin / "gh")
    (fake_bin / "gh").chmod(0o755)
    env = dict(HOME=str(home), PATH=f"{fake_bin}:{os.environ['PATH']}",
               XDG_STATE_HOME=str(home / "state"), XDG_CONFIG_HOME=str(home / "config"),
               XDG_CACHE_HOME=str(home / "cache"), LC_ALL="C.UTF-8",
               TERM="tmux-256color", GIT_CONFIG_GLOBAL="/dev/null",
               GIT_CONFIG_NOSYSTEM="1", GIT_ALLOW_PROTOCOL="",
               GH_PROMPT_DISABLED="1", COBALT_FAKE_GH_STATE=str(state),
               PS1="$ ")
    subprocess.run(["git", "init", "-q", "-b", "main", str(s.repo)], env=env, check=True)
    subprocess.run(["git", "-C", str(s.repo), "remote", "add", "origin",
                    "https://github.com/octocat/cobalt-smoke.git"], env=env, check=True)
    (s.repo / "a.txt").write_text("SMOKE EDITOR CONTENT\n")
    s.t("new-session", "-d", "-s", SESSION, "-x", str(WIDTH), "-y", str(HEIGHT),
        "-c", str(s.repo), "env -i " +
        " ".join(f"{k}={shlex.quote(v)}" for k, v in env.items()) +
        " bash --norc --noprofile")
    s.t("set-option", "-g", "window-size", "manual")
    s.t("set-option", "-t", SESSION, "status", "off")
    before, after, code = (s.work / n for n in ("stty.before", "stty.after", "exit-code"))
    s.type(f"stty -g > {before}; {shlex.quote(str(s.binary))} --workspace --buffers top "
           f"--no-lsp a.txt; printf '%s' $? > {code}; stty -g > {after}\n")
    s.wait("cobalt starts", lambda sc: s.display("#{alternate_on}") == "1" and "NORMAL" in sc)
    s.shows("SMOKE EDITOR CONTENT")
    return state


def command(s, title):
    s.keys("Space", "c", "c")
    s.type(title)
    s.shows(title)
    s.keys("Enter")


def leave(s):
    s.keys("Space", "b", "c")
    s.shows("SMOKE EDITOR CONTENT")


def quit_editor(s):
    s.keys("Space", "q")
    after = s.work / "stty.after"
    s.wait("editor exits", lambda _sc: s.display("#{alternate_on}") == "0" and
           after.exists() and after.stat().st_size > 0)
    s.check("exit status zero", (s.work / "exit-code").read_text() == "0")
    s.check("terminal mode restored", (s.work / "stty.before").read_bytes() == after.read_bytes())
    s.check("cursor visible", s.display("#{cursor_flag}") == "1")


def normal(s, state):
    s.start("PR shortcut")
    s.keys("Space", "g", "p")
    s.shows("Smoke pull request")
    s.check_poll("reads PR list via fake gh", lambda: invoked(state, ["pr", "list"]))
    s.save("pr-list")
    s.keys("Enter")
    s.shows("Deterministic pull request description", "Checks:", "build")
    s.keys("Tab")
    s.shows("new smoke line", "old smoke line")
    s.check_poll("loads PR diff", lambda: invoked(state, ["pr", "diff", "42"]))
    s.save("pr-diff")
    s.keys("Escape")
    s.shows("2 pull requests", "Smoke pull request")
    s.keys("C")
    s.shows("PR comment")
    s.type("Smoke review comment")
    s.keys("Enter")
    s.check_poll("submitted comment invokes gh", lambda: invoked(state, ["pr", "comment", "42"]))
    s.shows("GitHub operation comple", "2 pull requests")
    leave(s)
    s.start("Actions shortcut")
    s.keys("Space", "g", "r")
    s.shows("Smoke workflow run")
    s.check_poll("reads workflow runs via fake gh", lambda: invoked(state, ["run", "list"]))
    s.save("actions-list")
    s.keys("Enter")
    s.shows("build [completed success]")
    s.keys("l")
    s.shows("deterministic smoke log")
    s.save("actions-log")
    leave(s)
    s.start("command palette")
    command(s, "GitHub: Pull requests")
    s.shows("Smoke pull request")
    leave(s)
    command(s, "GitHub: Actions")
    s.shows("Smoke workflow run")
    # Resize the actual terminal, then leave and quit using normal bindings.
    s.resize(90, 25)
    s.shows("Smoke workf")
    s.resize(WIDTH, HEIGHT)
    s.shows("Smoke workflow run")
    s.keys("F")
    s.shows("Rerun all jobs for run 501?")
    s.keys("n")
    s.shows("Smoke workflow run")
    s.check("declining rerun does not invoke gh", not invoked(state, ["run", "rerun"]))
    s.keys("F")
    s.shows("Rerun all jobs for run 501?")
    s.keys("y")
    s.check_poll("confirmed rerun invokes gh", lambda: invoked(state, ["run", "rerun", "501"]))
    s.shows("Requested rerun of all jobs for run 501")
    s.keys("d")
    s.shows("Dispatch workflow", "workflow (1/3)")
    s.keys("Tab")
    s.shows("ref (2/3)")
    s.keys("Tab", "C-u")
    s.shows("inputs (JSON) (3/3)")
    s.type('{"target":"smoke","dry_run":true,"count":2}')
    s.keys("Enter")
    s.shows("Dispatch CI at main?")
    s.keys("y")
    s.check_poll("confirmed dispatch invokes gh", lambda: invoked(state, ["workflow", "run"]))
    s.shows("Dispatched CI at main")
    payload = state / "dispatch-input.json"
    s.check("dispatch input passed through stdin", payload.exists() and
            json.loads(payload.read_text()) == {"target": "smoke", "dry_run": "true", "count": "2"})
    s.shows("Smoke workflow run", absent=("Refreshing runs",))
    s.start("responsive during a slow CLI call")
    (state / "mode").write_text("slow")
    before = len(calls(state))
    s.keys("r")
    s.check_poll("slow refresh starts", lambda: len(calls(state)) > before)
    s.keys("Space", "b", "c")
    s.shows("SMOKE EDITOR CONTENT", timeout=2)
    quit_editor(s)


def failure(s, state):
    s.start("missing authentication")
    s.keys("Space", "g", "p")
    s.wait("authentication error shown", lambda sc: any(
        text in sc.lower() for text in ("auth login", "authentication", "not logged in")))
    s.save("auth-error")
    leave(s)
    s.start("service failure")
    (state / "mode").write_text("error")
    s.keys("Space", "g", "r")
    s.wait("service error shown", lambda sc: any(text in sc for text in
           ("503", "Smoke service unavailable", "GitHub server error")))
    s.save("service-error")
    leave(s)
    quit_editor(s)


def main():
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else
                  SCRIPTS.parent / "_build/default/bin/cobalt.exe").resolve()
    if not binary.is_file() or not shutil.which("tmux"):
        raise SystemExit("Build Cobalt first and ensure tmux is installed")
    screens = Path(tempfile.mkdtemp(prefix="cobalt-github-smoke-screens.", dir="/tmp"))
    print(f"Screens and gh calls: {screens}", flush=True)
    failed = False
    for mode, test in (("ok", normal), ("auth", failure)):
        with tempfile.TemporaryDirectory(prefix="cobalt-github-smoke.") as directory:
            work = Path(directory)
            captures = screens / mode
            captures.mkdir()
            s = Smoke(binary, work, captures)
            try:
                state = launch(s, SCRIPTS / "github_fake_gh.py", mode)
                test(s, state)
                mutations = state / "mutations.jsonl"
                recorded = [json.loads(line) for line in mutations.read_text().splitlines()] \
                    if mutations.exists() else []
                if mode == "ok":
                    s.check("only expected mocked mutations recorded", len(recorded) == 3 and
                            recorded[0][:3] == ["pr", "comment", "42"] and
                            "--body=Smoke review comment" in recorded[0] and
                            recorded[1][:3] == ["run", "rerun", "501"] and
                            recorded[2][:2] == ["workflow", "run"] and
                            "--ref=main" in recorded[2] and recorded[2][-1] == "CI", repr(recorded))
                else:
                    s.check("error smoke does not mutate", not recorded)
            except Abort:
                failed = True
            finally:
                for name in ("calls.jsonl", "mutations.jsonl", "dispatch-input.json"):
                    log = work / "state" / name
                    if log.exists():
                        shutil.copyfile(log, captures / name)
                subprocess.run(s.tmux + ["kill-server"], capture_output=True)
                shutil.rmtree(s.socket_dir, ignore_errors=True)
            failed |= bool(s.failures)
    if failed:
        raise SystemExit("FAIL: native GitHub workspace smoke")
    print("PASS: native GitHub workspace smoke")


if __name__ == "__main__":
    main()
