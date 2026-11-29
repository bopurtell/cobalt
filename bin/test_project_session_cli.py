"""Real standalone PTY coverage for project sessions: save on quit, restore on a
directory launch, the launches that never restore, skipped files, an unreadable
session file, the palette commands and the debounced checkpoint.

Every launch uses a private XDG_STATE_HOME; the real state directory is never read
or written."""

import hashlib
import os
from pathlib import Path
import re
import signal
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).absolute().parents[1] / "examples" / "hosted_editor"))
from test_hosted_editor import terminal


ALPHA = "let alpha = 1\nlet second_alpha = 2\n"
BETA = "let beta = 1\nlet second_beta = 2\nlet third_beta = 3\n"
PALETTE = "╭─ Commands"


def tile(text, name):
    return re.search(rf"╭─ {re.escape(name)}\*?(?= |:|─|╮)", text) is not None


def editor_cursor(tty, marker, offset):
    if not tty.screen.cursor_on(marker):
        return False
    row = "".join(tty.screen.lines[tty.screen.row])
    return tty.screen.col == row.index(marker) + offset


def command(tty, query, title=None):
    title = title or query
    selected_first = re.compile(rf"│ > {re.escape(query)} +│[^\n]*\n"
                                rf"[^\n]*│ > {re.escape(title)} +")
    tty.send(b" cc" + query.encode("ascii"))
    tty.wait(lambda: PALETTE in tty.text and selected_first.search(tty.text),
             f"{title!r} first and selected")
    tty.send(b"\r")


def open_file(tty, name):
    tty.send(b" ff" + name.encode("ascii"))
    tty.wait(lambda: "1/1 matches" in tty.text and "Discovery complete" in tty.text,
             f"picker selects {name}")
    tty.send(b"\r")
    tty.wait(lambda: PALETTE not in tty.text and "╭─ Files" not in tty.text
             and f"{name}" in tty.text, f"{name} opened")


def quit_editor(tty, before):
    tty.send(b" q")
    tty.finish(before)


class Project:
    def __init__(self, root):
        self.root = root
        self.dir = root / "project"
        self.sub = self.dir / "src" / "deep"
        self.sub.mkdir(parents=True)
        (self.dir / "dune-project").write_text("(lang dune 3.0)\n")
        (self.dir / "alpha.ml").write_text(ALPHA)
        (self.dir / "beta.ml").write_text(BETA)
        self.state = root / "state"
        self.canonical = os.path.realpath(self.dir)
        key = hashlib.md5(self.canonical.encode()).hexdigest()[:16]
        self.session = self.state / "cobalt" / "sessions" / f"{key}.sexp"

    def write_session(self, tabs, active=0, layout="Workspace"):
        rows = " ".join(f"((path {path}) (line {line}) (column {column}))"
                        for path, line, column in tabs)
        self.session.parent.mkdir(parents=True, exist_ok=True)
        self.session.write_text(
            f"((version 1) (root {self.canonical}) (saved_at \"2026-11-29 12:00:00Z\")"
            f" (buffers ((tabs ({rows})) (active ({active})) (split ())))"
            f" (layout (((presentation {layout}) (preset ())"
            " (visible_tiles (problems status)) (directory_side false))))"
            " (silver_binding ()))\n")

    def session_text(self):
        return self.session.read_text()


def restore_round_trip(binary, project, env):
    # a) Directory launch: open two files, move, split, apply a layout and hide
    # Status; quit writes the session.
    with terminal([binary, "--no-lsp", "--workspace", str(project.dir)], env) as (tty, before):
        tty.see("dune-project")
        open_file(tty, "alpha.ml")
        open_file(tty, "beta.ml")
        tty.send(b"jjl")
        tty.wait(lambda: editor_cursor(tty, "let third_beta", 1), "cursor on third_beta")
        tty.send(b" sn")
        tty.see("Editor split opened")
        command(tty, "Layout: Default")
        tty.wait(lambda: tile(tty.text, "Problems") and tile(tty.text, "Status"), "Default layout")
        tty.send(b" vt")
        tty.wait(lambda: not tile(tty.text, "Status"), "Status hidden")
        quit_editor(tty, before)
    text = project.session_text()
    for expected in (f"(root {project.canonical})", "((path alpha.ml) (line 1) (column 1))",
                     "((path beta.ml) (line 3) (column 2))", "(active (0))",
                     "(split (((other 1) (active_secondary true))))", "(presentation Workspace)",
                     "(preset (Default))", "(visible_tiles (problems silver-overview))",
                     "(silver_binding ())"):
        assert expected in text, (expected, text)

    # Relaunch without --workspace: the same tabs, split, cursor and layout.
    with terminal([binary, "--no-lsp", str(project.dir)], env) as (tty, before):
        def restored():
            text = tty.text
            return ("Restored 2 tabs" in text and "1:alpha.ml" in text and "2:beta.ml" in text
                    and "let alpha = 1" in text and "let third_beta = 3" in text
                    and tile(text, "Problems") and tile(text, "Silver: Overview")
                    and not tile(text, "Status") and "dune-project" not in text
                    and editor_cursor(tty, "let alpha = 1", 0))
        tty.wait(restored, "restored tabs, split, layout and notice")
        tty.send(b" sf")
        tty.wait(lambda: editor_cursor(tty, "let third_beta", 1), "other pane keeps its cursor")
        quit_editor(tty, before)


def bare_launch_in_subdirectory(binary, project, env):
    # b) Bare `cobalt` in a subdirectory restores the project root's session.
    project.write_session([("beta.ml", 2, 5)], layout="Workspace")
    with terminal([binary, "--no-lsp"], env, cwd=project.sub) as (tty, before):
        tty.wait(lambda: "Restored 1 tab" in tty.text and editor_cursor(tty, "let second_beta", 4),
                 "subdirectory launch restores the root's session")
        quit_editor(tty, before)
    assert "((path beta.ml) (line 2) (column 5))" in project.session_text()


def file_launch(binary, project, env):
    # c) A FILE launch does not restore, and its quit overwrites the session.
    project.write_session([("alpha.ml", 1, 1), ("beta.ml", 1, 1)], active=1)
    with terminal([binary, "--no-lsp", "--workspace", str(project.dir / "alpha.ml")], env) as (
        tty, before
    ):
        tty.see("let alpha = 1")
        time.sleep(0.5)
        assert "Restored" not in tty.text and "beta.ml" not in tty.text, tty.text
        quit_editor(tty, before)
    text = project.session_text()
    assert "alpha.ml" in text and "beta.ml" not in text, text


def no_restore(binary, project, env):
    # d) --no-restore keeps the directory browser.
    project.write_session([("beta.ml", 1, 1)])
    with terminal([binary, "--no-lsp", "--no-restore", str(project.dir)], env) as (tty, before):
        tty.see("dune-project", "alpha.ml", "beta.ml")
        time.sleep(0.5)
        assert "Restored" not in tty.text and "let beta" not in tty.text, tty.text
        quit_editor(tty, before)


def skipped_and_unreadable(binary, project, env):
    # e) A missing file is skipped with one notice.
    # Zen shows feedback on the full-width bottom row.
    project.write_session([("gone.ml", 1, 1), ("alpha.ml", 2, 1)], active=0, layout="Zen")
    with terminal([binary, "--no-lsp", str(project.dir)], env) as (tty, before):
        tty.wait(lambda: "Restored 1 tab; skipped 1 missing: gone.ml" in tty.text
                 and editor_cursor(tty, "let second_alpha", 0), "missing file skipped")
        quit_editor(tty, before)

    # An unreadable file is moved aside and the editor starts normally.
    project.session.write_text("(cobalt_session (version 99) garbage")
    bad = Path(str(project.session) + ".bad")
    with terminal([binary, "--no-lsp", str(project.dir)], env) as (tty, before):
        tty.see("Session file was unreadable; moved to", "dune-project")
        assert bad.exists() and "garbage" in bad.read_text()
        quit_editor(tty, before)
    assert project.session.exists() and "(version 1)" in project.session_text()


def palette(binary, project, env):
    # f) Restore from the palette after a FILE start, then forget.
    project.write_session([("alpha.ml", 1, 1), ("beta.ml", 3, 1)], active=1)
    with terminal([binary, "--no-lsp", "--workspace", str(project.dir / "alpha.ml")], env) as (
        tty, before
    ):
        tty.see("let alpha = 1")
        command(tty, "Session: Restore last session")
        tty.wait(lambda: "Restored 2 tabs" in tty.text and "2:beta.ml" in tty.text
                 and editor_cursor(tty, "let third_beta", 0), "palette restore")
        command(tty, "Session: Forget this project's session")
        tty.see("Forgot session for")
        tty.wait(lambda: not project.session.exists(), "session file removed")
        # Forgetting suppresses saving until the next change, so quitting now
        # leaves no file behind.
        quit_editor(tty, before)
    assert not project.session.exists()


def checkpoint(binary, project, env):
    # g) Without a clean quit, the debounced checkpoint has recorded the tabs.
    with terminal([binary, "--no-lsp", "--no-restore", str(project.dir)], env) as (tty, before):
        tty.see("dune-project")
        open_file(tty, "beta.ml")
        open_file(tty, "alpha.ml")
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline and not (
                project.session.exists() and "alpha.ml" in project.session_text()):
            time.sleep(0.1)
        tty.process.send_signal(signal.SIGKILL)
        tty.process.wait(timeout=5)
    text = project.session_text()
    assert "((path beta.ml)" in text and "((path alpha.ml)" in text and "(active (1))" in text, text


def configured_no_restore(binary, project, env):
    # h) Session.set_restore false in config.ml behaves as --no-restore; the palette
    # command still restores.
    config = project.root / "config" / "cobalt" / "config.ml"
    config.parent.mkdir(parents=True, exist_ok=True)
    config.write_text("let () = Cobalt_config.Session.set_restore false\n")
    project.write_session([("beta.ml", 1, 1)])
    try:
        with terminal([binary, "--no-lsp", str(project.dir)], env) as (tty, before):
            tty.see("dune-project", "alpha.ml", "beta.ml")
            time.sleep(0.5)
            assert "Restored" not in tty.text and "let beta" not in tty.text, tty.text
            command(tty, "Session: Restore last session")
            tty.wait(lambda: "Restored 1 tab" in tty.text and "let beta = 1" in tty.text,
                     "palette restore with Session.set_restore false")
            quit_editor(tty, before)
    finally:
        config.unlink()
    assert "((path beta.ml)" in project.session_text()


def main():
    binary = str(Path(sys.argv[1]).resolve(strict=True))
    with tempfile.TemporaryDirectory(prefix="cobalt-project-session-cli-") as temporary:
        root = Path(temporary)
        env = dict(os.environ, HOME=temporary, TMPDIR=temporary, XDG_RUNTIME_DIR=temporary,
                   TERM="xterm-256color", COLORTERM="truecolor", LC_ALL="C.UTF-8",
                   XDG_CONFIG_HOME=str(root / "config"), XDG_STATE_HOME=str(root / "state"),
                   XDG_CACHE_HOME=str(root / "cache"), XDG_DATA_HOME=str(root / "data"))
        project = Project(root)
        restore_round_trip(binary, project, env)
        bare_launch_in_subdirectory(binary, project, env)
        file_launch(binary, project, env)
        no_restore(binary, project, env)
        skipped_and_unreadable(binary, project, env)
        palette(binary, project, env)
        configured_no_restore(binary, project, env)
        checkpoint(binary, project, env)
        assert (project.dir / "alpha.ml").read_text() == ALPHA
        assert (project.dir / "beta.ml").read_text() == BETA
    print("Project session CLI: quit save and directory restore (tabs, split, cursors, layout),"
          " root from a subdirectory, FILE and --no-restore launches, skipped and unreadable"
          " sessions, palette restore/forget, Session.set_restore false, and checkpoint after SIGKILL")


if __name__ == "__main__":
    main()
