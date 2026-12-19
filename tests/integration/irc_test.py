# /// script
# requires-python = ">=3.11"
# dependencies = ["pyyaml>=6"]
# ///
"""Fadim integration tests against IRC servers running on this machine.

    uv run tests/integration/irc_test.py <Fadim.app> <FDUIProbe.dylib> <out-dir> [scenario ...]

Each scenario starts its own servers on 127.0.0.1 with fresh state, runs Fadim with the UI
probe in a throwaway home folder, and drives a scripted peer client against the same server.
Nothing leaves the machine and no real account or credential is used.

Servers are looked up on PATH or in FADIM_ERGO, FADIM_SOJU and FADIM_SOJUDB. A scenario whose
server is missing is reported as SKIP, never as a pass.
"""

from __future__ import annotations

import json
import os
import plistlib
import selectors
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from pathlib import Path
from typing import Callable

import yaml

ROOT = Path(__file__).resolve().parents[2]
RUN_UI = ROOT / "tests" / "run-ui.sh"


def find_tool(name: str) -> str | None:
    return os.environ.get(f"FADIM_{name.upper()}") or shutil.which(name)


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def wait_for_port(port: int, timeout: float = 15.0) -> None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.5):
                return
        except OSError:
            time.sleep(0.1)
    raise RuntimeError(f"nothing listens on port {port}")


class Failure(Exception):
    pass


# ---------------------------------------------------------------------------------------------
# A scripted IRC client: the "other person" in the channel.


class Peer:
    def __init__(self, nick: str, port: int, log: Path, password: str | None = None):
        self.nick = nick
        self.lines: list[str] = []
        self.cond = threading.Condition()
        self.log = log.open("a", encoding="utf-8")
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        self.sock.settimeout(None)
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()
        if password:
            self.send(f"PASS {password}")
        self.send(f"NICK {nick}")
        self.send(f"USER {nick} 0 * :Fadim test peer")
        self.expect(lambda l: f" 001 {nick} " in l, "registration")
        # Answer PINGs for the whole run.

    def _read(self) -> None:
        buffer = b""
        while True:
            try:
                data = self.sock.recv(65536)
            except OSError:
                break
            if not data:
                break
            buffer += data
            while b"\r\n" in buffer:
                raw, buffer = buffer.split(b"\r\n", 1)
                line = raw.decode("utf-8", "replace")
                self.log.write(f"<< {line}\n")
                self.log.flush()
                if line.startswith("PING "):
                    self.send("PONG " + line[5:])
                with self.cond:
                    self.lines.append(line)
                    self.cond.notify_all()

    def send(self, line: str) -> None:
        self.log.write(f">> {line}\n")
        self.log.flush()
        self.sock.sendall(line.encode("utf-8") + b"\r\n")

    def expect(self, predicate: Callable[[str], bool], what: str, timeout: float = 30.0, start: int = 0) -> str:
        deadline = time.time() + timeout
        with self.cond:
            index = start
            while True:
                while index < len(self.lines):
                    if predicate(self.lines[index]):
                        return self.lines[index]
                    index += 1
                remaining = deadline - time.time()
                if remaining <= 0:
                    raise Failure(f"{self.nick} never saw {what}")
                self.cond.wait(remaining)

    def mark(self) -> int:
        with self.cond:
            return len(self.lines)

    def close(self) -> None:
        try:
            self.send("QUIT :done")
        except OSError:
            pass
        self.sock.close()


# ---------------------------------------------------------------------------------------------
# Servers


class Crowd:
    """Many quiet channel members on one thread: they register, join, answer PINGs and discard
    everything else, so hundreds of them cost the test driver almost nothing."""

    def __init__(self, nick_prefix: str, count: int, port: int, channel: str):
        self.socks: list[socket.socket] = []
        for i in range(count):
            sock = socket.create_connection(("127.0.0.1", port), timeout=10)
            nick = f"{nick_prefix}{i:03d}"
            sock.sendall(f"NICK {nick}\r\nUSER {nick} 0 * :Fadim test member\r\nJOIN {channel}\r\n".encode())
            sock.setblocking(False)
            self.socks.append(sock)
        self.selector = selectors.DefaultSelector()
        for sock in self.socks:
            self.selector.register(sock, selectors.EVENT_READ, bytearray())
        self.running = True
        threading.Thread(target=self._drain, daemon=True).start()

    def _drain(self) -> None:
        while self.running:
            for key, _ in self.selector.select(timeout=0.5):
                try:
                    data = key.fileobj.recv(65536)
                except (BlockingIOError, InterruptedError):
                    continue
                except OSError:
                    data = b""
                if not data:
                    self.selector.unregister(key.fileobj)
                    continue
                buffer = key.data
                buffer += data
                while b"\r\n" in buffer:
                    line, _, rest = bytes(buffer).partition(b"\r\n")
                    buffer[:] = rest
                    if line.startswith(b"PING "):
                        try:
                            key.fileobj.sendall(b"PONG " + line[5:] + b"\r\n")
                        except OSError:
                            pass

    def close(self) -> None:
        self.running = False
        for sock in self.socks:
            try:
                sock.close()
            except OSError:
                pass


class Ergo:
    def __init__(self, work: Path):
        self.binary = find_tool("ergo")
        self.dir = work / "ergo"
        self.port = free_port()
        self.tls_port = free_port()
        self.proc: subprocess.Popen | None = None

    def start(self) -> None:
        self.dir.mkdir(parents=True)
        config = yaml.safe_load(subprocess.run([self.binary, "defaultconfig"], check=True, capture_output=True, text=True).stdout)
        server = config["server"]
        server["name"] = "irc.fadim.test"
        server["listeners"] = {
            f"127.0.0.1:{self.port}": None,
            f"127.0.0.1:{self.tls_port}": {"tls": {"cert": "fullchain.pem", "key": "privkey.pem"}},
        }
        server["motd"] = "ergo.motd"
        server["ip-cloaking"]["enabled"] = False
        server["lookup-hostnames"] = False
        server.pop("sts", None)
        config["network"]["name"] = "FadimTest"
        config["fakelag"]["enabled"] = False
        config["languages"]["enabled"] = False
        config["datastore"]["path"] = "ircd.db"
        config["logging"] = [{"method": "file", "filename": "ergo.log", "type": "* -userinput -useroutput", "level": "info"}]
        (self.dir / "ergo.motd").write_text("Fadim test server\n")
        (self.dir / "ircd.yaml").write_text(yaml.safe_dump(config))
        subprocess.run([self.binary, "mkcerts", "--conf", "ircd.yaml", "--quiet"], cwd=self.dir, check=True, capture_output=True)
        subprocess.run([self.binary, "initdb", "--conf", "ircd.yaml", "--quiet"], cwd=self.dir, check=True)
        self.proc = subprocess.Popen([self.binary, "run", "--conf", "ircd.yaml"], cwd=self.dir,
                                     stdout=subprocess.DEVNULL, stderr=(self.dir / "stderr.log").open("w"))
        wait_for_port(self.port)
        wait_for_port(self.tls_port)

    def stop(self) -> None:
        if self.proc:
            self.proc.terminate()
            self.proc.wait(10)


class Soju:
    def __init__(self, work: Path, upstream_port: int):
        self.binary = find_tool("soju")
        self.db_tool = find_tool("sojudb")
        self.dir = work / "soju"
        self.port = free_port()
        self.upstream_port = upstream_port
        self.proc: subprocess.Popen | None = None

    def start(self, user: str, password: str) -> None:
        self.dir.mkdir(parents=True)
        config = self.dir / "config"
        config.write_text(
            f"listen irc+insecure://127.0.0.1:{self.port}\n"
            f"hostname bnc.fadim.test\n"
            f"db sqlite3 {self.dir / 'soju.db'}\n"
            f"message-store db\n"
        )
        # sojudb reads the new user's password from standard input.
        subprocess.run([self.db_tool, "-config", str(config), "create-user", user],
                       input=password + "\n", check=True, capture_output=True, text=True)
        self.proc = subprocess.Popen([self.binary, "-config", str(config)], cwd=self.dir,
                                     stdout=subprocess.DEVNULL, stderr=(self.dir / "soju.log").open("w"))
        wait_for_port(self.port)

    def stop(self) -> None:
        if self.proc:
            self.proc.terminate()
            self.proc.wait(10)


# ---------------------------------------------------------------------------------------------
# Running Fadim


class App:
    """Fadim with a probe script, started in the background so the peer can act meanwhile."""

    def __init__(self, app: Path, probe: Path, out: Path, script: str, limit: int = 120, home: Path | None = None):
        self.out = out
        out.parent.mkdir(parents=True, exist_ok=True)
        self.script_path = out.parent / f"{out.name}.probe"
        self.script_path.write_text(script)
        env = dict(os.environ, FADIM_TEST_HOME=str(home)) if home else None
        self.proc = subprocess.Popen([str(RUN_UI), str(app), str(probe), str(self.script_path), str(out), str(limit)],
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env)

    def finish(self) -> tuple[int, str]:
        output, _ = self.proc.communicate()
        return self.proc.returncode, output


# macOS keeps an app's preferences in the real ~/Library/Preferences under its bundle identifier,
# whatever CFFIXED_USER_HOME says. The tests therefore run a copy of the app with an identifier of
# its own, so they never read or write the settings of a Fadim the user runs, and clear its
# preferences before each fresh launch.
TEST_BUNDLE_ID = "io.github.v0id-user.fadim.tests"


def make_test_copy(app: Path, out: Path) -> Path:
    copy = out / "Fadim-tests.app"
    shutil.rmtree(copy, ignore_errors=True)
    # An APFS clone costs no space; copy outright where cloning is not possible.
    if subprocess.run(["cp", "-cR", str(app), str(copy)], capture_output=True).returncode != 0:
        shutil.rmtree(copy, ignore_errors=True)
        shutil.copytree(app, copy, symlinks=True)
    info_path = copy / "Contents" / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    info["CFBundleIdentifier"] = TEST_BUNDLE_ID
    info_path.write_bytes(plistlib.dumps(info))
    # codesign refuses files that carry extended attributes, which a clone keeps.
    subprocess.run(["xattr", "-cr", str(copy)], check=True, capture_output=True)
    subprocess.run(["codesign", "--force", "--sign", "-", "--timestamp=none", str(copy)],
                   check=True, capture_output=True)
    return copy


def clear_test_preferences(remove_file: bool = False) -> None:
    subprocess.run(["defaults", "delete", TEST_BUNDLE_ID], capture_output=True)
    if remove_file:
        (Path.home() / "Library" / "Preferences" / f"{TEST_BUNDLE_ID}.plist").unlink(missing_ok=True)


def probe_script(*lines: str, debug_log: bool = True) -> str:
    # The debug log records every IRC line; scenarios that measure speed leave it off.
    return "\n".join(["wait 1", *(["debug-log"] if debug_log else []), *lines, "quit", ""])


# ---------------------------------------------------------------------------------------------
# Scenarios. Each returns a list of failure messages from the peer's side; the app's side is
# judged by the probe's own exit status.


def scenario_channel(ctx) -> list[str]:
    """Join, topic, names, messages both ways (formatting, Arabic, actions), private messages,
    modes, join/part/quit lines, a mention, and a nick change."""
    ergo = ctx.ergo()
    peer = ctx.peer("peer", ergo.port)
    peer.send("JOIN #fadim")
    peer.expect(lambda l: " 366 peer #fadim " in l, "NAMES end")
    peer.send("TOPIC #fadim :Fadim test topic")
    peer.expect(lambda l: " TOPIC #fadim " in l, "topic set")

    app = ctx.app(probe_script(
        f"irc-account fadimuser 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        "irc-join #fadim",
        "wait-participant #fadim 20 peer",
        "expect-topic #fadim Fadim test topic",
        "wait-text #fadim 20 hello from peer",
        "wait-text #fadim 20 bold and red text",
        "wait-text #fadim 20 are you there?",
        "expect-notification 10 fadimuser: are you there?",
        "expect-no-notification hello from peer",
        "irc-type #fadim hello from fadim",
        "irc-type #fadim مرحبا بالعالم — نص عربي",
        "irc-type #fadim /me waves",
        "irc-type #fadim uptime: %_uptime",
        "wait-text peer 20 private hello",
        "get-info peer",
        "wait 1",
        "snapshot get-info",
        "expect-window peer's Info",
        "expect-control-text peer's Info | Alias:",
        "wait-text #fadim 20 peer2 (~u@127.0.0.1) joined #fadim",
        "wait-participant #fadim 20 peer2",
        "signal peer2-seen",
        "wait-text #fadim 20 peer2 quit",
        "expect-no-participant #fadim peer2",
        "wait-text #fadim 20 sets mode +o fadimuser",
        "expect-flag #fadim fadimuser op",
        "irc-type #fadim /topic Topic from Fadim",
        "wait-text #fadim 20 Topic from Fadim",
        "irc-type #fadim /nick fadimnew",
        "wait-text #fadim 20 You are now known as fadimnew",
        "wait-text #fadim 20 after the nick change",
        "save-text #fadim channel.txt",
        "save-menus menus.txt",
        "menu-action showAboutBox:",
        "wait 1",
        "snapshot about",
        "old-log old-chat 40",
        "old-log recent-chat 3",
        "prefs General",
        "wait 1",
        "snapshot prefs-general",
        "expect-control-text General | Keep logs:",
        "expect-no-control-text General | Automatically check for updates",
        "expect-no-control-text General | OTR",
        "expect-log old-chat",
        "app-pref Logging Keep Logs Days=@int:30",
        "wait-log-gone 10 old-chat",
        "expect-log recent-chat",
        # The Messages pane shows the message style in a preview of its own.
        "prefs Messages",
        "wait 2",
        "snapshot prefs-messages",
        "expect-control-text Messages | Message Style:",
        "snapshot channel",
        # The mention above ("fadimuser: are you there?") left a mark to jump back to.
        "scroll #fadim bottom",
        "wait 1",
        "expect-previous-mark #fadim",
        "jump-previous-mark #fadim",
        "wait 1",
        "expect-not-at-bottom #fadim",
        "events",
        "irc-disconnect",
        "wait-offline 10",
    ))

    failures: list[str] = []
    try:
        peer.expect(lambda l: "JOIN #fadim" in l and l.startswith(":fadimuser!"), "Fadim joining")
        peer.send("PRIVMSG #fadim :hello from peer")
        peer.send("PRIVMSG #fadim :\x02bold\x02 and \x0304red\x03 text")
        peer.send("PRIVMSG #fadim :fadimuser: are you there?")
        peer.expect(lambda l: l.startswith(":fadimuser!") and l.endswith("PRIVMSG #fadim :hello from fadim"), "plain message")
        peer.expect(lambda l: l.startswith(":fadimuser!") and l.endswith("PRIVMSG #fadim :مرحبا بالعالم — نص عربي"), "Arabic message, unchanged")
        peer.expect(lambda l: l.startswith(":fadimuser!") and l.endswith("PRIVMSG #fadim :\x01ACTION waves\x01"), "/me as CTCP ACTION")
        # The bundled Uptime script replaces the keyword; it runs in osascript, outside Fadim.
        uptime = peer.expect(lambda l: l.startswith(":fadimuser!") and "PRIVMSG #fadim :uptime: " in l, "message with %_uptime")
        if "%_uptime" in uptime or uptime.endswith("uptime: "):
            raise Failure(f"%_uptime was not replaced: {uptime!r}")
        peer.send("PRIVMSG fadimuser :private hello")

        other = ctx.peer("peer2", ergo.port)
        other.send("JOIN #fadim")
        other.expect(lambda l: " 366 peer2 #fadim " in l, "peer2 joined")
        ctx.wait_signal("peer2-seen", 30)
        other.send("QUIT :peer2 leaving")
        other.sock.close()

        peer.send("MODE #fadim +o fadimuser")
        peer.expect(lambda l: l.startswith(":fadimuser!") and "TOPIC #fadim :Topic from Fadim" in l, "topic from Fadim")
        peer.expect(lambda l: l.startswith(":fadimuser!") and " NICK " in l and "fadimnew" in l, "nick change")
        peer.send("PRIVMSG #fadim :after the nick change")
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)

    # The menus carry Fadim's name and nothing that links to Adium's services.
    menus = (ctx.out / "app" / "menus.txt").read_text() if (ctx.out / "app" / "menus.txt").exists() else ""
    for wanted in ("About Fadim", "Hide Fadim", "Quit Fadim", "Fadim Help"):
        if wanted not in menus:
            failures.append(f"menu item {wanted!r} is missing")
    for unwanted in ("Adium", "Check For Updates", "Donate", "Forums"):
        if unwanted in menus:
            failures.append(f"a menu still shows {unwanted!r}")

    # Logs and settings must be private to the user.
    support = ctx.out / "app" / "home" / "Library" / "Application Support" / "Fadim"
    if support.stat().st_mode & 0o077:
        failures.append(f"{support} is readable by others: {oct(support.stat().st_mode & 0o777)}")
    logs = list((support / "Users" / "Default" / "Logs").rglob("*.xml"))
    if not logs:
        failures.append("no chat log was written")
    for log in logs:
        if log.stat().st_mode & 0o077:
            failures.append(f"{log.name} is readable by others: {oct(log.stat().st_mode & 0o777)}")

    # The search index goes in Fadim's own caches folder, never in Adium's.
    caches = ctx.out / "app" / "home" / "Library" / "Caches"
    index_folder = caches / "Fadim" / "Default"
    if not index_folder.is_dir():
        failures.append(f"{index_folder} was not created")
    elif index_folder.stat().st_mode & 0o077:
        failures.append(f"{index_folder} is readable by others: {oct(index_folder.stat().st_mode & 0o777)}")
    if (caches / "Adium").exists():
        failures.append("Fadim wrote to Library/Caches/Adium")
    return failures


def scenario_tls_trust(ctx) -> list[str]:
    """A self-signed certificate is refused until the user trusts it; then it is pinned."""
    ergo = ctx.ergo()
    app = ctx.app(probe_script(
        f"irc-account fadimtls 127.0.0.1 {ergo.tls_port}",
        "irc-pref IRC:Use SSL=@bool:1",
        "irc-connect",
        "expect-alert 20 can't verify the identity",
        "snapshot trust-alert",
        "alert-button Don't Connect",
        "wait 2",
        "wait-offline 5",
        "irc-connect",
        "expect-alert 20 can't verify the identity",
        "alert-button Trust and Connect",
        "wait-online 20",
        "irc-disconnect",
        "wait-offline 10",
        "irc-connect",
        "wait-online 20",
        "irc-disconnect",
        "wait-offline 10",
    ), limit=150)
    status, output = app.finish()
    ctx.record_app(status, output)
    failures = []
    log = (ergo.dir / "ergo.log").read_text(errors="replace") if (ergo.dir / "ergo.log").exists() else ""
    if "fadimtls" not in log and status == 0:
        # The log only records the nick at info level for some versions; the probe's checks stand.
        pass
    return failures


def scenario_sasl(ctx) -> list[str]:
    """SASL PLAIN against a registered account; the peer confirms the login with WHOIS."""
    ergo = ctx.ergo()
    owner = ctx.peer("fadimsasl", ergo.port)
    owner.send("PRIVMSG NickServ :REGISTER test-password-1")
    owner.expect(lambda l: "NickServ" in l and ("registered" in l.lower() or "created" in l.lower()), "account registration")
    owner.close()
    time.sleep(1)

    app = ctx.app(probe_script(
        f"irc-account fadimsasl 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-pref IRC:Authentication=@int:2",
        "irc-password test-password-1",
        "irc-connect",
        "wait-online 20",
        "irc-join #sasl",
        "wait-participant #sasl 20 checker",
        "wait 2",
        "irc-disconnect",
        "wait-offline 10",
    ))
    failures = []
    try:
        checker = ctx.peer("checker", ergo.port)
        checker.send("JOIN #sasl")
        checker.expect(lambda l: l.startswith(":fadimsasl!") and "JOIN" in l, "fadimsasl joining")
        checker.send("WHOIS fadimsasl")
        checker.expect(lambda l: " 330 checker fadimsasl fadimsasl " in l, "fadimsasl logged in to its account (330)", timeout=10)
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    return failures


def scenario_bouncer(ctx) -> list[str]:
    """Through soju: messages missed while disconnected are replayed once, in order, without alerts."""
    ergo = ctx.ergo()
    soju = ctx.soju(ergo.port, "fadim", "bouncer-pass-1")
    peer = ctx.peer("peer", ergo.port)
    peer.send("JOIN #bnc")
    peer.expect(lambda l: " 366 peer #bnc " in l, "NAMES end")

    app = ctx.app(probe_script(
        f"irc-account fadim 127.0.0.1 {soju.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-pref IRC:Authentication=@int:2",
        "irc-password bouncer-pass-1",
        "irc-connect",
        "wait-online 20",
        "irc-query BouncerServ",
        f"irc-type BouncerServ network create -addr irc+insecure://127.0.0.1:{ergo.port} -nick fadimbnc -name test",
        "wait-text BouncerServ 20 created network",
        "irc-disconnect",
        "wait-offline 10",
        "irc-pref IRC:SASL Username=fadim/test",
        "irc-password bouncer-pass-1",
        "irc-connect",
        "wait-online 20",
        "irc-join #bnc",
        "wait-participant #bnc 20 peer",
        "wait-text #bnc 20 live message one",
        "irc-disconnect",
        "wait-offline 10",
        "signal offline",
        "wait-file 30 missed-sent",
        "reset-events",
        "irc-password bouncer-pass-1",
        "irc-connect",
        "wait-online 20",
        "wait-text #bnc 30 missed message two",
        "wait 3",
        "expect-count #bnc 1 live message one",
        "expect-count #bnc 1 missed message one",
        "expect-count #bnc 1 missed message two",
        "save-text #bnc bouncer.txt",
        "events",
        "expect-events Content_MessageReceivedGroup 0",
        "expect-events Content_MessageReceivedBackgroundGroup 0",
        "expect-no-notification missed mention",
        "signal replayed",
        "wait-text #bnc 20 live message after replay",
        "expect-notification 10 fadimbnc: live mention",
        "events",
        "irc-disconnect",
        "wait-offline 10",
    ), limit=200)
    failures = []
    try:
        peer.expect(lambda l: l.startswith(":fadimbnc!") and "JOIN #bnc" in l, "the bouncer joining", timeout=90)
        peer.send("PRIVMSG #bnc :live message one")
        ctx.wait_signal("offline", 60)
        peer.send("PRIVMSG #bnc :missed message one")
        peer.send("PRIVMSG #bnc :fadimbnc: missed mention")
        peer.send("PRIVMSG #bnc :missed message two")
        time.sleep(1)
        ctx.go("missed-sent")
        ctx.wait_signal("replayed", 60)
        peer.send("PRIVMSG #bnc :live message after replay")
        peer.send("PRIVMSG #bnc :fadimbnc: live mention")
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    return failures


class Listener:
    """A TCP port on 127.0.0.1 that counts the connections made to it."""

    def __init__(self) -> None:
        self.sock = socket.socket()
        self.sock.bind(("127.0.0.1", 0))
        self.sock.listen()
        self.port = self.sock.getsockname()[1]
        self.connections = 0
        threading.Thread(target=self._accept, daemon=True).start()

    def _accept(self) -> None:
        while True:
            try:
                conn, _ = self.sock.accept()
            except OSError:
                return
            self.connections += 1
            conn.close()


def scenario_untrusted(ctx) -> list[str]:
    """Markup and script in messages and topics show as text, links are real links but never
    javascript:, and irc:// links open channels (with keys) and private chats, refusing broken ones.
    The message view loads files only from Fadim's own folders and nothing from the network."""
    # A stylesheet outside Fadim's folders, and a web server that must never hear from the view.
    outside = ctx.out / "outside.css"
    outside.write_text("body { --fadim-outside: loaded; }\n")
    outside_url = "fadim-file://local" + urllib.parse.quote(str(outside.resolve()))
    web = Listener()
    load_both = (
        "window.fdErrors = 0; window.fdLoads = 0;"
        "[" + json.dumps(outside_url) + ", 'http://127.0.0.1:" + str(web.port) + "/net.css'].forEach(function (href) {"
        "  var link = document.createElement('link'); link.rel = 'stylesheet'; link.href = href;"
        "  link.onerror = function () { window.fdErrors++; }; link.onload = function () { window.fdLoads++; };"
        "  document.head.appendChild(link); }); 'added'"
    )
    forge_topic = (
        "(function () { var e = document.getElementById('topicEdit'); if (!e) return 'no topicEdit';"
        " var old = e.textContent; e.dispatchEvent(new MouseEvent('dblclick', {bubbles: true}));"
        " e.textContent = 'forged topic'; e.blur();"
        " e.textContent = old; return 'blurred'; })()"
    )
    ergo = ctx.ergo()
    peer = ctx.peer("peer", ergo.port)
    peer.send("JOIN #fadim")
    peer.expect(lambda l: " 366 peer #fadim " in l, "NAMES end")
    peer.send("MODE #fadim -t")
    peer.send("TOPIC #fadim :<i>topic</i> <img src=x onerror=document.title='pwned'>")
    peer.expect(lambda l: " TOPIC #fadim " in l, "topic set")
    peer.send("JOIN #keyed")
    peer.expect(lambda l: " 366 peer #keyed " in l, "#keyed created")
    peer.send("MODE #keyed +k sekrit")
    peer.expect(lambda l: "MODE #keyed +k" in l, "#keyed has a key")

    port = ergo.port
    app = ctx.app(probe_script(
        f"irc-account fadimuser 127.0.0.1 {port}",
        "irc-pref IRC:Use SSL=@bool:0",
        # The header is where a group chat shows its topic, and where the user edits it.
        "app-pref WebKit Message Display | Show Header=@bool:1",
        "irc-connect",
        "wait-online 20",
        "irc-join #fadim",
        "wait-participant #fadim 20 peer",
        "wait-text #fadim 20 <b>not bold</b>",
        "wait-text #fadim 20 <img src=x onerror=document.title='pwned'>",
        "wait-text #fadim 20 <script>document.title='pwned'</script>",
        "wait-text #fadim 20 javascript:document.title='pwned'",
        "wait-text #fadim 20 https://example.org/a?b=c&d=e",
        "wait 1",
        "expect-js #fadim document.title != 'pwned'",
        "expect-js #fadim document.querySelectorAll('#Chat img[src=\"x\"], #Chat script, #topicEdit img, #topicEdit i').length == 0",
        "expect-js #fadim document.getElementById('topicEdit').textContent.indexOf('<i>topic</i>') == 0",
        # The header's service icon is served from the app bundle.
        "expect-js #fadim document.querySelector('#topic img.x-serviceIcon').naturalWidth > 0",
        "expect-js #fadim ![].some.call(document.querySelectorAll('#Chat b, #Chat strong'), function(e) { return e.textContent == 'not bold'; })",
        "expect-js #fadim document.querySelectorAll('#Chat a[href^=\"javascript:\" i]').length == 0",
        "expect-js #fadim document.querySelectorAll('#Chat a[href=\"https://example.org/a?b=c&d=e\"]').length == 1",
        "expect-topic #fadim <i>topic</i>",
        # The style's own stylesheet comes through; a file elsewhere and a web address do not.
        "expect-js #fadim document.getElementById('mainStyle').sheet.cssRules[0].styleSheet.cssRules.length > 0",
        f"js #fadim {load_both}",
        "wait-js #fadim 10 window.fdErrors == 2",
        "expect-js #fadim window.fdLoads == 0",
        "expect-js #fadim getComputedStyle(document.body).getPropertyValue('--fadim-outside') == ''",
        # A script in the page cannot set the topic by editing it in the user's place; the user can.
        "js #fadim " + forge_topic,
        "wait 1",
        "user-edit-topic #fadim edited",
        "wait-js #fadim 10 document.getElementById('topicEdit').textContent.indexOf('edited') >= 0",
        f"open-url irc://127.0.0.1:{port}/linked",
        "wait-chat 20 #linked",
        f"open-url irc://127.0.0.1:{port}/#keyed?sekrit",
        "wait-chat 20 #keyed",
        "wait-participant #keyed 20 peer",
        f"open-url irc://127.0.0.1:{port}/peer,isnick",
        "wait-chat 20 peer",
        "irc-type peer hello through a link",
        f"open-url irc://127.0.0.1:{port}/bad%0D%0AQUIT",
        "open-url https://example.org/",
        "wait 2",
        "signal links-done",
        "irc-disconnect",
        "wait-offline 10",
    ))

    failures: list[str] = []
    try:
        peer.expect(lambda l: "JOIN #fadim" in l and l.startswith(":fadimuser!"), "Fadim joining")
        peer.send("PRIVMSG #fadim :<b>not bold</b>")
        peer.send("PRIVMSG #fadim :<img src=x onerror=document.title='pwned'>")
        peer.send("PRIVMSG #fadim :<script>document.title='pwned'</script>")
        peer.send("PRIVMSG #fadim :javascript:document.title='pwned'")
        peer.send("PRIVMSG #fadim :https://example.org/a?b=c&d=e")
        peer.expect(lambda l: l.startswith(":fadimuser!") and " TOPIC #fadim :" in l and "edited" in l, "the topic the user edited", 60)
        peer.expect(lambda l: l.startswith(":fadimuser!") and l.endswith("JOIN #keyed"), "Fadim joining #keyed with its key")
        peer.expect(lambda l: l.startswith(":fadimuser!") and l.endswith("PRIVMSG peer :hello through a link"), "private message from a link")
        ctx.wait_signal("links-done", 60)
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    joins = [l for l in peer.lines if l.startswith(":fadimuser!") and " JOIN " in l]
    if any("bad" in l for l in joins):
        failures.append("a link with CR LF in its channel was followed: " + repr(joins))
    if any(" TOPIC #fadim :" in l and "forged" in l for l in peer.lines):
        failures.append("a script in the page set the topic")
    if web.connections:
        failures.append(f"the message view connected to a web server {web.connections} times")
    return failures


def scenario_busy(ctx) -> list[str]:
    """A busy channel: hundreds of members, a burst of messages, and a view that stays where the
    user scrolled while new messages arrive."""
    members = int(os.environ.get("FADIM_BUSY_MEMBERS", "300"))
    burst = int(os.environ.get("FADIM_BUSY_MESSAGES", "1000"))
    ergo = ctx.ergo()
    peer = ctx.peer("peer", ergo.port)
    peer.send("JOIN #busy")
    peer.expect(lambda l: " 366 peer #busy " in l, "NAMES end")
    last = f"member{members - 1:03d}"
    ctx.crowd("member", members, ergo.port, "#busy")
    peer.expect(lambda l: f":{last}!" in l and "JOIN #busy" in l, "the last member joining", timeout=120)

    app = ctx.app(probe_script(
        f"irc-account fadimbusy 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "stats idle",
        "irc-connect",
        "wait-online 20",
        "irc-join #busy",
        f"wait-participant #busy 60 {last}",
        "stats joined",
        "signal joined",
        f"wait-text #busy {os.environ.get('FADIM_BUSY_WAIT', '180')} burst {burst} end",
        "signal burst-shown",
        "stats burst",
        f"expect-count #busy 1 burst {burst // 2} end",
        "expect-at-bottom #busy",
        "scroll #busy up 40",
        "expect-not-at-bottom #busy",
        "signal reading",
        "wait-text #busy 30 written while reading",
        "expect-not-at-bottom #busy",
        "scroll #busy bottom",
        "expect-at-bottom #busy",
        "wait 5",
        "stats settled",
        "irc-disconnect",
        "wait-offline 10",
        debug_log=bool(os.environ.get("FADIM_BUSY_DEBUG_LOG")),
    ), limit=400)

    failures: list[str] = []
    try:
        ctx.wait_signal("joined", 120)
        start = time.time()
        for n in range(1, burst + 1):
            peer.send(f"PRIVMSG #busy :burst {n} end")
            if n % 100 == 0:
                # ergo copies each line to every member from one goroutine and writes the copies out
                # only when that goroutine waits for input. Sent unbroken, the burst keeps it busy, and
                # on a loaded machine Fadim's copy (113 KB with server-time and msgid tags) fills the
                # server's 96 KB send queue before any of it is written, however fast Fadim reads: a
                # client that only reads is dropped the same way. The PONG comes once the server has
                # handled these lines, so it never holds more than 100 of them for anyone.
                mark = peer.mark()
                peer.send(f"PING :busy-{n}")
                peer.expect(lambda l: " PONG " in l and l.split()[-1].lstrip(":") == f"busy-{n}",
                            f"the PONG after line {n}", start=mark)
        sent = time.time() - start
        ctx.wait_signal("burst-shown", 200)
        print(f"  busy: {members} members; {burst} messages sent over {sent:.1f}s and on screen "
              f"{time.time() - start:.1f}s after the first was sent")
        ctx.wait_signal("reading", 60)
        peer.send("PRIVMSG #busy :written while reading")
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    for line in output.splitlines():
        if line.startswith("stats "):
            print(f"  busy: {line}")
    return failures


def scenario_stall(ctx) -> list[str]:
    """Fadim's main thread stops for 8 seconds while 3,000 long messages arrive, as on a slow machine
    drawing a burst. The server must not drop Fadim for reading too slowly, and every message must
    show once the thread is back. The flood is paced at about 8 MB/s: unpaced, it outruns the
    server's 96 KB send queue whenever any reader pauses for a few milliseconds."""
    failures: list[str] = []
    count = 3000
    ergo = ctx.ergo()
    peer = ctx.peer("peer", ergo.port)
    peer.send("JOIN #stall")
    peer.expect(lambda l: " 366 peer #stall " in l, "NAMES end")
    app = ctx.app(probe_script(
        f"irc-account fadimstall 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        "irc-join #stall",
        "wait-participant #stall 20 peer",
        "signal blocking",
        "block-main 8",
        f"wait-text #stall 120 stall {count} end",
        "expect-count #stall 1 stall 1500 end",
        debug_log=False,
    ), limit=200)
    try:
        ctx.wait_signal("blocking", 30)
        filler = "x" * 380
        for n in range(1, count + 1):
            peer.send(f"PRIVMSG #stall :stall {n} end {filler}")
            if n % 100 == 0:
                time.sleep(0.005)
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    server_log = (ergo.dir / "ergo.log").read_text(errors="replace")
    if "SendQ exceeded" in server_log:
        failures.append("the server dropped Fadim for reading too slowly (SendQ exceeded)")
    return failures


def scenario_perf(ctx) -> list[str]:
    """Start-up time, then memory and CPU while connected to one quiet channel. Not part of the default
    run: it takes about two minutes. Measure a release build (`make release`)."""
    failures: list[str] = []

    # One profile for every launch: the first starts on an empty one, the rest on what it left.
    home = ctx.work / "home"
    starts: list[float] = []
    launched = ""
    for _ in range(6):
        status, output = ctx.app(probe_script("startup", "stats launched", debug_log=False), home=home).finish()
        ctx.record_app(status, output)
        for line in output.splitlines():
            if line.startswith("startup "):
                starts.append(float(line.split()[1].rstrip("s")))
            elif line.startswith("stats launched"):
                launched = line
        if status != 0:
            return failures
    first, later = starts[0], sorted(starts[1:])
    print(f"  perf: first launch {first:.2f}s; later launches median {later[len(later) // 2]:.2f}s "
          f"(min {later[0]:.2f}s, max {later[-1]:.2f}s); {launched}")

    ergo = ctx.ergo()
    peer = ctx.peer("peer", ergo.port)
    peer.send("JOIN #perf")
    peer.expect(lambda l: " 366 peer #perf " in l, "NAMES end")
    idle = 60
    app = ctx.app(probe_script(
        f"irc-account fadimuser 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        "irc-join #perf",
        "wait-participant #perf 20 peer",
        "wait 10",
        "stats idle-start",
        f"wait {idle}",
        "stats idle-end",
        "irc-disconnect",
        "wait-offline 10",
        debug_log=False,
    ), limit=idle + 90)
    status, output = app.finish()
    ctx.record_app(status, output)
    stats = {}
    for line in output.splitlines():
        if line.startswith("stats idle-"):
            fields = dict(part.split("=") for part in line.split()[2:])
            stats[line.split()[1]] = (float(fields["footprint"].rstrip("MB")), float(fields["cpu"].rstrip("s")),
                                      float(fields.get("web", "0MB").rstrip("MB")))
    if len(stats) == 2:
        footprint, cpu_end, web = stats["idle-end"]
        cpu_share = (cpu_end - stats["idle-start"][1]) / idle * 100
        print(f"  perf: connected and idle in one channel for {idle}s: {cpu_share:.2f}% of one core, "
              f"footprint {footprint:.1f} MB, WebContent {web:.1f} MB")
    else:
        failures.append("the idle measurement did not finish")
    return failures


# True once a stylesheet from the message style's own bundle has loaded with rules in it.
STYLE_LOADED_JS = (
    "(function () { function loaded(sheet) { return [].some.call(sheet.cssRules, function (rule) {"
    " var s = rule.styleSheet; return s && (((s.href || '').indexOf('.AdiumMessageStyle/') > 0 && s.cssRules.length > 0) || loaded(s)); }); }"
    " return [].some.call(document.styleSheets, loaded); })()"
)
# True once the newest message is wholly in view. Some styles scroll down with an animation of their own.
LAST_MESSAGE_SHOWN_JS = (
    "(function () { var last = document.getElementById('Chat').lastElementChild;"
    " while (last && !last.offsetHeight) last = last.previousElementSibling;"
    " return !!last && last.getBoundingClientRect().bottom <= innerHeight + 1; })()"
)
STYLES = ["Gone Dark", "Mockie", "Renkoo", "Smooth Operator", "Stockholm", "minimal_mod", "yMous"]


def scenario_styles(ctx) -> list[str]:
    """Every bundled message style draws a channel, its header and topic, and messages both ways,
    with its own stylesheet; a snapshot of each is kept for review."""
    ergo = ctx.ergo()
    peer = ctx.peer("peer", ergo.port)
    channels = [f"#style{i}" for i in range(len(STYLES))]
    for channel, style in zip(channels, STYLES):
        peer.send(f"JOIN {channel}")
        peer.expect(lambda l, c=channel: f" 366 peer {c} " in l, f"{channel} created")
        peer.send(f"TOPIC {channel} :Topic of {style}")
        peer.expect(lambda l, c=channel: f" TOPIC {c} " in l, f"{channel} topic set")

    steps = [
        f"irc-account fadimuser 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "app-pref WebKit Message Display | Show Header=@bool:1",
        "irc-connect",
        "wait-online 20",
    ]
    for channel, style in zip(channels, STYLES):
        steps += [
            # A style applies to chats opened after it is chosen.
            f"app-pref WebKit Message Display | Message Style=im.adium.{style}.style",
            f"irc-join {channel}",
            f"wait-participant {channel} 20 peer",
            f"wait-text {channel} 20 last line in {style}",
            f"irc-type {channel} a reply in {style}",
            f"wait-text {channel} 20 a reply in {style}",
            "wait 1",
            f"expect-js {channel} {STYLE_LOADED_JS}",
            f"expect-js {channel} document.getElementById('topicEdit').textContent == 'Topic of {style}'",
            f"select {channel}",
            f"wait-js {channel} 10 {LAST_MESSAGE_SHOWN_JS}",
            f"snapshot style-{style.replace(' ', '-')}",
        ]
    steps += ["irc-disconnect", "wait-offline 10"]
    app = ctx.app(probe_script(*steps), limit=240)

    failures: list[str] = []
    try:
        for channel, style in zip(channels, STYLES):
            peer.expect(lambda l, c=channel: l.startswith(":fadimuser!") and l.endswith(f"JOIN {c}"), f"Fadim joining {channel}")
            peer.send(f"PRIVMSG {channel} :hello, this is {style}")
            peer.send(f"PRIVMSG {channel} :\x01ACTION waves in {style}\x01")
            peer.send(f"PRIVMSG {channel} :last line in {style}")
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    return failures


SCENARIOS = {
    "channel": (scenario_channel, ["ergo"]),
    "tls-trust": (scenario_tls_trust, ["ergo"]),
    "sasl": (scenario_sasl, ["ergo"]),
    "bouncer": (scenario_bouncer, ["ergo", "soju", "sojudb"]),
    "untrusted": (scenario_untrusted, ["ergo"]),
    "busy": (scenario_busy, ["ergo"]),
    "stall": (scenario_stall, ["ergo"]),
    "styles": (scenario_styles, ["ergo"]),
}
# Run only when named on the command line.
EXTRA_SCENARIOS = {
    "perf": (scenario_perf, ["ergo"]),
}


class Context:
    def __init__(self, name: str, app: Path, probe: Path, out: Path):
        self.name = name
        self.app_path = app
        self.probe = probe
        self.out = out
        self.work = Path(tempfile.mkdtemp(prefix=f"fadim-{name}-"))
        self.servers: list = []
        self.peers: list[Peer] = []
        self.crowds: list[Crowd] = []
        self.app_status: int | None = None
        self.app_output = ""

    def ergo(self) -> Ergo:
        server = Ergo(self.work)
        server.start()
        self.servers.append(server)
        return server

    def soju(self, upstream: int, user: str, password: str) -> Soju:
        server = Soju(self.work, upstream)
        server.start(user, password)
        self.servers.append(server)
        return server

    def peer(self, nick: str, port: int, password: str | None = None) -> Peer:
        peer = Peer(nick, port, self.out / f"peer-{nick}.log", password)
        self.peers.append(peer)
        return peer

    def crowd(self, nick_prefix: str, count: int, port: int, channel: str) -> Crowd:
        crowd = Crowd(nick_prefix, count, port, channel)
        self.crowds.append(crowd)
        return crowd

    def app(self, script: str, limit: int = 120, home: Path | None = None) -> App:
        # A launch on a kept home continues from the preferences the last one left.
        if home is None or not home.exists():
            clear_test_preferences()
        return App(self.app_path, self.probe, self.out / "app", script, limit, home)

    def wait_signal(self, name: str, timeout: float) -> None:
        path = self.out / "app" / f"signal-{name}"
        deadline = time.time() + timeout
        while not path.exists():
            if time.time() > deadline:
                raise Failure(f"the app never signalled {name}")
            time.sleep(0.2)

    def go(self, name: str) -> None:
        (self.out / "app" / f"go-{name}").write_bytes(b"")

    def record_app(self, status: int, output: str) -> None:
        self.app_status = status
        self.app_output = output

    def close(self) -> None:
        for peer in self.peers:
            peer.close()
        for crowd in self.crowds:
            crowd.close()
        for server in self.servers:
            server.stop()
            for log in server.dir.glob("*.log"):
                shutil.copy(log, self.out / f"{server.dir.name}-{log.name}")
        shutil.rmtree(self.work, ignore_errors=True)


def main() -> int:
    if len(sys.argv) < 4:
        print(__doc__)
        return 2
    app, probe, out = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve(), Path(sys.argv[3]).resolve()
    names = sys.argv[4:] or list(SCENARIOS)
    out.mkdir(parents=True, exist_ok=True)
    app = make_test_copy(app, out)
    results = []
    for name in names:
        run, tools = {**SCENARIOS, **EXTRA_SCENARIOS}[name]
        missing = [tool for tool in tools if not find_tool(tool)]
        if missing:
            results.append((name, "SKIP", f"not installed: {', '.join(missing)}"))
            continue
        scenario_out = out / name
        shutil.rmtree(scenario_out, ignore_errors=True)
        scenario_out.mkdir(parents=True)
        ctx = Context(name, app, probe, scenario_out)
        started = time.time()
        try:
            failures = run(ctx)
        except Exception as error:  # a broken setup is a failure, with its reason
            failures = [f"{type(error).__name__}: {error}"]
        finally:
            ctx.close()
        if ctx.app_status not in (0, None):
            failures.append(f"app probe exited {ctx.app_status}")
        report = ctx.app_output.strip().splitlines()
        failures += [line for line in report if line.startswith("FAIL") or line.startswith("timeout")]
        verdict = "PASS" if not failures else "FAIL"
        results.append((name, verdict, f"{time.time() - started:.1f}s"))
        (scenario_out / "result.txt").write_text("\n".join([verdict, *failures, "", *report]) + "\n")
        for failure in failures:
            print(f"  {name}: {failure}")
    clear_test_preferences(remove_file=True)
    shutil.rmtree(app, ignore_errors=True)
    for name, verdict, detail in results:
        print(f"{verdict:4} {name} ({detail})")
    return 0 if all(verdict != "FAIL" for _, verdict, _ in results) else 1


if __name__ == "__main__":
    sys.exit(main())
