"""Phase 3 Silver auto-connect through ordinary standalone startup.

Configuration enables it with the real setting (Silver.set_auto_connect, keyed on
a .silver marker); shares come from the owner-only fixture file and a fake peer,
so no real runtime, state or configuration directory is read or written.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sys
import tempfile
import threading
import time

from test_silver_cli import editor, wait
from test_silver_quick_launch_cli import send


def see(ui, marker, seconds=10):
    deadline = time.monotonic() + seconds
    while marker not in ui.output and time.monotonic() < deadline:
        time.sleep(.02)
    if marker not in ui.output:
        dump = os.getenv("COBALT_TEST_DUMP")
        if dump:
            Path(dump).write_bytes(bytes(ui.output))
        raise AssertionError((marker, bytes(ui.output[-3000:])))


# Cell-diff rendering can split a notice where it overlaps earlier text, so
# match its distinctive tail.
AUTO = b"(auto)"


def test(binary):
    with tempfile.TemporaryDirectory(prefix="cobalt-silver-auto-") as temp:
        directory = Path(temp).resolve()
        roots = {name: directory / name for name in ("alpha", "beta", "plain")}
        for root in roots.values():
            root.mkdir()
            # Pin each project root even when TMPDIR is inside a git checkout.
            (root / "dune-project").write_text("")
        (roots["alpha"] / ".silver").mkdir()
        (roots["beta"] / ".silver").mkdir()
        files = {name: root / "code.txt" for name, root in roots.items()}
        for name, file in files.items():
            file.write_text(f"AUTO_{name.upper()}_FILE\n")
        config = directory / "cobalt" / "config.ml"
        config.parent.mkdir()
        config.write_text('open Cobalt_config\n'
                          'let () = if Project.has_marker ".silver" then Silver.set_auto_connect true\n')
        fixture = directory / "shares.sexp"
        env = dict(os.environ, HOME=temp, XDG_CONFIG_HOME=temp, XDG_RUNTIME_DIR=temp,
                   XDG_CACHE_HOME=os.path.join(temp, "cache"),
                   XDG_STATE_HOME=os.path.join(temp, "state"),
                   COBALT_SILVER_SHARE_FIXTURE=str(fixture), TERM="xterm-256color",
                   COLORTERM="truecolor", LC_ALL="C.UTF-8")
        requests = []

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def result(self, text):
                data = text.encode()
                self.send_response(200)
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                requests.append((self.path, ""))
                self.result("((protocol_versions (1))(capabilities (simulation))(instance_id peer))")

            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"])).decode()
                requests.append((self.path, body))
                if self.path == "/api/v1/snapshot":
                    projects = " ".join(
                        f"((id {name})(root ((path {json.dumps(str(root))}))))"
                        for name, root in roots.items())
                    self.result(f"(Ok ((projects ({projects}))(jobs ())(artifacts ())"
                                "(cursor ((instance_id peer)(sequence 0)))))")
                elif self.path == "/api/v1/simulation" and "(operation Get)" in body:
                    self.result("(Ok ((configured true)(discovery ())(discovery_digest ())"
                                "(discovery_job ())(discovery_error ())(attempts ())(detail ())))")
                else:
                    self.send_response(500)
                    self.end_headers()

        with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            endpoint = f"http://127.0.0.1:{server.server_port}"

            def publish(*offers):
                data = " ".join(
                    f"((offer_id {offer})(endpoint {endpoint})(instance_id peer)"
                    f"(project_id {name})(project_root {json.dumps(str(roots[name]))}))"
                    for offer, name in offers)
                temporary = directory / "new.sexp"
                temporary.write_text(f"(cobalt-share-fixture-v1 {data})")
                temporary.chmod(0o600)
                temporary.replace(fixture)

            def quit(ui):
                send(ui, [b"\x1b", b" q"])
                assert ui.process.wait(timeout=4) == 0

            def no_daemon_start():
                # Only the share path: no explicit open-project, no provider discovery.
                assert all(path != "/api/v1/open-project" and "Discover" not in body
                           for path, body in requests), requests

            try:
                # Setting true, one matching offer among others: connects once, at startup.
                publish(("share-alpha", "alpha"), ("share-beta", "beta"))
                with editor(binary, files["alpha"], env, [], width=220) as ui:
                    # The first launch also compiles the configuration.
                    see(ui, b"AUTO_ALPHA_FILE", seconds=120)
                    see(ui, AUTO)
                    wait(lambda: any(path == "/api/v1/simulation" and "(project alpha)" in body
                                     for path, body in requests))
                    no_daemon_start()
                    assert not any("(project beta)" in body for _, body in requests), requests
                    quit(ui)

                # Two matching offers: never guess.
                requests.clear()
                publish(("share-one", "alpha"), ("share-two", "alpha"))
                with editor(binary, files["alpha"], env, [], width=220) as ui:
                    see(ui, b"AUTO_ALPHA_FILE", seconds=60)
                    see(ui, b"shares for this project")
                    assert requests == [], requests
                    quit(ui)

                # Only a non-matching offer: one quiet notice, no I/O, no retry.
                requests.clear()
                publish(("share-beta", "beta"))
                with editor(binary, files["alpha"], env, [], width=220) as ui:
                    see(ui, b"AUTO_ALPHA_FILE", seconds=60)
                    see(ui, b"No Silver share for this project")
                    publish(("share-alpha", "alpha"))
                    time.sleep(1)
                    assert requests == [], requests
                    assert b"(auto)" not in ui.output
                    # The palette entry reruns the same lookup on demand.
                    send(ui, [b" cc", b"silver reconnect", b"\r"])
                    see(ui, AUTO)
                    no_daemon_start()
                    quit(ui)

                # Explicit flags always win: no lookup, no auto-connect.
                requests.clear()
                publish(("share-alpha", "alpha"))
                flags = ["--silver-endpoint", "http://127.0.0.1:1",
                         "--silver-project", str(roots["alpha"])]
                with editor(binary, files["alpha"], env, flags, width=220) as ui:
                    see(ui, b"AUTO_ALPHA_FILE", seconds=60)
                    time.sleep(1.5)
                    assert requests == [], requests
                    assert b"(auto)" not in ui.output and b"No Silver share" not in ui.output
                    send(ui, [b" cc", b"silver reconnect"])
                    time.sleep(.5)
                    assert b"Reconnect (auto)" not in ui.output
                    quit(ui)

                # Setting false (no marker): no lookup and no notice at startup.
                with editor(binary, files["plain"], env, [], width=220) as ui:
                    see(ui, b"AUTO_PLAIN_FILE", seconds=60)
                    time.sleep(1.5)
                    assert requests == [], requests
                    assert b"(auto)" not in ui.output and b"No Silver share" not in ui.output
                    quit(ui)
            finally:
                server.shutdown()
    print("Silver auto-connect: setting-driven startup, ambiguity, no match, palette, flags win")


if __name__ == "__main__":
    test(str(Path(sys.argv[1]).resolve()))
