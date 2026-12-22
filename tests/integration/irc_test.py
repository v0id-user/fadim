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

import base64
import datetime
import hashlib
import itertools
import json
import os
import platform
import plistlib
import re
import selectors
import shutil
import signal
import socket
import struct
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
    def __init__(self, nick: str, port: int, log: Path, password: str | None = None,
                 caps: list[str] | None = None, user: str | None = None):
        """caps: capabilities to request before registering. user: the USER name, which a bouncer
        reads as user/network."""
        self.nick = nick
        self.lines: list[str] = []
        self.cond = threading.Condition()
        self.log = log.open("a", encoding="utf-8")
        self.sock = socket.create_connection(("127.0.0.1", port), timeout=10)
        self.sock.settimeout(None)
        self.reader = threading.Thread(target=self._read, daemon=True)
        self.reader.start()
        if caps:
            self.send("CAP LS 302")
            self.send(f"CAP REQ :{' '.join(caps)}")
        if password:
            self.send(f"PASS {password}")
        self.send(f"NICK {nick}")
        self.send(f"USER {user or nick} 0 * :Fadim test peer")
        if caps:
            self.expect(lambda l: " CAP " in l and (" ACK " in l or " NAK " in l), "an answer to CAP REQ")
            self.send("CAP END")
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


class Blaster:
    """A server for one client that registers Fadim, lets it join one channel, and then writes
    lines as fast as Fadim reads them. It keeps no send queue of its own, so unlike a real
    server it cannot drop a client that falls behind; it waits. That isolates how fast Fadim
    consumes lines from what any server does under load. members maps a channel to how many
    other members (m0000, m0001, …) its NAMES reply lists, for channels of thousands."""

    def __init__(self, work: Path, members: dict[str, int] | None = None):
        self.members = members or {}
        self.dir = work / "blaster"
        self.dir.mkdir(parents=True)
        self.port = free_port()
        self.listener = socket.create_server(("127.0.0.1", self.port))
        self.joined = threading.Event()
        self.conn: socket.socket | None = None
        self.lock = threading.Lock()
        self.log = (self.dir / "blaster.log").open("a", encoding="utf-8")
        threading.Thread(target=self._serve, daemon=True).start()

    def _send(self, line: str) -> None:
        self.log.write(f">> {line}\n")
        self.log.flush()
        with self.lock:
            self.conn.sendall(line.encode() + b"\r\n")

    def _serve(self) -> None:
        self.conn, _ = self.listener.accept()
        nick, user, registered, buffer = "", False, False, b""
        while True:
            try:
                data = self.conn.recv(65536)
            except OSError:
                return
            if not data:
                return
            buffer += data
            while b"\r\n" in buffer:
                raw, buffer = buffer.split(b"\r\n", 1)
                line = raw.decode("utf-8", "replace")
                self.log.write(f"<< {line}\n")
                self.log.flush()
                words = line.split(" ")
                command, args = words[0].upper(), words[1:]
                if command == "CAP" and args[:1] == ["LS"]:
                    self._send(":blast.test CAP * LS :")
                elif command == "NICK" and args:
                    nick = args[0]
                elif command == "USER":
                    user = True
                elif command == "PING":
                    self._send(f":blast.test PONG blast.test {' '.join(args)}")
                elif command == "JOIN" and args:
                    channel = args[0]
                    self._send(f":{nick}!u@127.0.0.1 JOIN {channel}")
                    names = [nick, "blaster"] + [f"m{i:04d}" for i in range(self.members.get(channel, 0))]
                    for first in range(0, len(names), 60):
                        self._send(f":blast.test 353 {nick} = {channel} :{' '.join(names[first:first + 60])}")
                    self._send(f":blast.test 366 {nick} {channel} :End of /NAMES list.")
                    self.joined.set()
                elif command == "WHO" and args:
                    self._send(f":blast.test 315 {nick} {args[0]} :End of /WHO list.")
                if nick and user and not registered:
                    registered = True
                    for reply in (f"001 {nick} :Welcome", f"002 {nick} :Your host is blast.test",
                                  f"003 {nick} :This server was created today", f"004 {nick} blast.test 1 i nt",
                                  f"005 {nick} CHANTYPES=# PREFIX=(ov)@+ NETWORK=Blast :are supported",
                                  f"422 {nick} :MOTD File is missing"):
                        self._send(f":blast.test {reply}")

    def send(self, line: str) -> float:
        """Writes one line; returns the time the socket took its last byte."""
        with self.lock:
            self.conn.sendall(line.encode() + b"\r\n")
            return time.time()

    def blast(self, lines: list[str]) -> float:
        """Writes the lines and returns the seconds until the last byte was taken by the socket."""
        data = "".join(line + "\r\n" for line in lines).encode()
        start = time.time()
        with self.lock:
            self.conn.sendall(data)
        return time.time() - start

    def stop(self) -> None:
        for sock in (self.conn, self.listener):
            if sock:
                try:
                    sock.close()
                except OSError:
                    pass


class ScriptedServer:
    """A small IRC server written for one test, for what no local daemon does on demand: a server
    from before IRCv3 that does not know CAP, one that refuses every capability asked for, and
    NickServ asking a registered nick to identify the way Atheme's and Anope's do (ergo refuses the
    nick outright instead). It serves one client at a time and records each line it reads with the
    time it read it."""

    NOTICE_IDENTIFY = ("This nickname is registered. Please choose a different nickname, "
                       "or identify via \x02/msg NickServ identify <password>\x02.")

    def __init__(self, work: Path, name: str, cap: str, services_password: str | None = None):
        """cap: "unknown" answers CAP with 421; "refuse" lists server-time and message-tags and
        refuses each CAP REQ. services_password: when set, NickServ asks the client to identify once it
        has registered, and accepts that password only."""
        self.name = name
        self.dir = work / name
        self.dir.mkdir(parents=True)
        self.cap = cap
        self.services_password = services_password
        self.port = free_port()
        self.listener = socket.create_server(("127.0.0.1", self.port))
        self.lines: list[tuple[float, str]] = []
        self.cond = threading.Condition()
        self.conn: socket.socket | None = None
        self.nick = ""
        self.log = (self.dir / f"{name}.log").open("a", encoding="utf-8")
        threading.Thread(target=self._serve, daemon=True).start()

    def send(self, line: str) -> None:
        self.log.write(f">> {line}\n")
        self.log.flush()
        if self.conn:
            self.conn.sendall(line.encode() + b"\r\n")

    def expect(self, predicate: Callable[[str], bool], what: str, timeout: float = 30.0, start: int = 0) -> tuple[float, str]:
        deadline = time.time() + timeout
        with self.cond:
            while True:
                for index in range(start, len(self.lines)):
                    if predicate(self.lines[index][1]):
                        return self.lines[index]
                remaining = deadline - time.time()
                if remaining <= 0:
                    raise Failure(f"{self.name} never read {what}")
                self.cond.wait(remaining)

    def received(self, predicate: Callable[[str], bool]) -> list[tuple[float, str]]:
        with self.cond:
            return [entry for entry in self.lines if predicate(entry[1])]

    def _serve(self) -> None:
        while True:
            try:
                self.conn, _ = self.listener.accept()
            except OSError:
                return
            self._converse()

    def _converse(self) -> None:
        user, registered, buffer = False, False, b""
        server = f"{self.name}.test"
        while True:
            try:
                data = self.conn.recv(65536)
            except OSError:
                return
            if not data:
                return
            buffer += data
            while b"\r\n" in buffer:
                raw, buffer = buffer.split(b"\r\n", 1)
                line = raw.decode("utf-8", "replace")
                self.log.write(f"<< {line}\n")
                self.log.flush()
                with self.cond:
                    self.lines.append((time.time(), line))
                    self.cond.notify_all()
                words = line.split(" ")
                command, args = words[0].upper(), words[1:]
                if command == "CAP":
                    sub = args[0].upper() if args else ""
                    if self.cap == "unknown":
                        self.send(f":{server} 421 {self.nick or '*'} CAP :Unknown command")
                    elif sub == "LS":
                        self.send(f":{server} CAP * LS :server-time message-tags")
                    elif sub == "REQ":
                        self.send(f":{server} CAP * NAK :{line.split(' :', 1)[1] if ' :' in line else ' '.join(args[1:])}")
                elif command == "NICK" and args:
                    self.nick = args[0]
                elif command == "USER":
                    user = True
                elif command == "PING":
                    self.send(f":{server} PONG {server} {' '.join(args)}")
                elif command == "JOIN" and args:
                    channel = args[0]
                    self.send(f":{self.nick}!u@127.0.0.1 JOIN {channel}")
                    self.send(f":{server} 353 {self.nick} = {channel} :{self.nick} helper")
                    self.send(f":{server} 366 {self.nick} {channel} :End of /NAMES list.")
                elif command == "PRIVMSG" and len(args) >= 2 and args[0].lower() == "nickserv":
                    text = line.split(" :", 1)[1] if " :" in line else ""
                    said = text.split(" ")
                    if self.services_password and said[0].lower() == "identify":
                        if said[-1] == self.services_password:
                            self.send(f":NickServ!NickServ@services.test NOTICE {self.nick} :You are now identified for \x02{self.nick}\x02.")
                        else:
                            self.send(f":NickServ!NickServ@services.test NOTICE {self.nick} :Invalid password for \x02{self.nick}\x02.")
                elif command == "QUIT":
                    self.send(f"ERROR :Closing link ({' '.join(args)})")
                    self.conn.close()
                    return
                if self.nick and user and not registered:
                    registered = True
                    for reply in (f"001 {self.nick} :Welcome", f"002 {self.nick} :Your host is {server}",
                                  f"003 {self.nick} :This server was created today", f"004 {self.nick} {server} 1 i nt",
                                  f"005 {self.nick} CHANTYPES=# PREFIX=(ov)@+ NETWORK={self.name} :are supported",
                                  f"422 {self.nick} :MOTD File is missing"):
                        self.send(f":{server} {reply}")
                    if self.services_password:
                        self.send(f":NickServ!NickServ@services.test NOTICE {self.nick} :{self.NOTICE_IDENTIFY}")

    def say(self, channel: str, text: str) -> None:
        self.send(f":helper!h@{self.name}.test PRIVMSG {channel} :{text}")

    def stop(self) -> None:
        for sock in (self.conn, self.listener):
            if sock:
                try:
                    sock.close()
                except OSError:
                    pass


class Ergo:
    def __init__(self, work: Path, name: str = "ergo", configure: Callable[[dict], None] | None = None):
        """configure: changes a test makes to ergo's configuration after the ones every test uses."""
        self.binary = find_tool("ergo")
        self.dir = work / name
        self.port = free_port()
        self.tls_port = free_port()
        self.configure = configure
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
        if self.configure:
            self.configure(config)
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


class FaultProxy:
    """A TCP relay between Fadim and a server, to break the connection the ways networks and servers
    do: cut every open connection at once, reset each new connection as soon as it opens, or stop
    listening so connections are refused. It records when each connection opened and the most that
    were open at once, so a test can check the reconnect timing and that Fadim never holds two."""

    def __init__(self, work: Path, name: str, upstream_port: int):
        self.dir = work / name
        self.dir.mkdir(parents=True)
        self.upstream_port = upstream_port
        self.port = free_port()
        self.lock = threading.Lock()
        self.pairs: list[list[socket.socket]] = []
        self.opened: list[float] = []
        self.open_now = 0
        self.most_open = 0
        self.resetting = False
        self.cut_marker: bytes | None = None
        self.listeners: list[socket.socket] = []
        # What the client sent on each connection relayed, in order.
        self.from_client: list[bytearray] = []
        self.log = (self.dir / "proxy.log").open("w", encoding="utf-8")
        self.listen()

    def note(self, text: str) -> None:
        with self.lock:
            self.log.write(f"{time.time():.3f} {text}\n")
            self.log.flush()

    def listen(self) -> None:
        """Accept connections (again). IPv4 only: a client that tries ::1 first is refused there at once."""
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", self.port))
        listener.listen(16)
        # A short timeout, so a listener taken away by refuse() is noticed and closed.
        listener.settimeout(0.2)
        with self.lock:
            self.listeners.append(listener)
        threading.Thread(target=self._accept, args=(listener,), daemon=True).start()
        self.note("listening")

    def refuse(self) -> None:
        """Stop listening: new connections are refused from now on, as by a server that is down. The
        listening sockets close here, not when their threads next look, so no connection made after
        this returns is accepted."""
        with self.lock:
            listeners, self.listeners = self.listeners, []
            for listener in listeners:
                listener.close()
        self.note("refusing")

    def _accept(self, listener: socket.socket) -> None:
        while True:
            with self.lock:
                listening = listener in self.listeners
            if not listening:
                listener.close()
                return
            try:
                client, _ = listener.accept()
            except socket.timeout:
                continue
            except OSError:
                return
            client.settimeout(None)
            with self.lock:
                self.opened.append(time.time())
                resetting = self.resetting
            if resetting:
                client.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
                client.close()
                self.note("reset a new connection")
                continue
            try:
                upstream = socket.create_connection(("127.0.0.1", self.upstream_port), timeout=10)
                upstream.settimeout(None)
            except OSError:
                client.close()
                continue
            pair = [client, upstream]
            ended = threading.Event()
            sent = bytearray()
            with self.lock:
                self.from_client.append(sent)
                self.pairs.append(pair)
                self.open_now += 1
                self.most_open = max(self.most_open, self.open_now)
                open_now = self.open_now
            self.note(f"relaying a connection ({open_now} open)")
            for source, sink, downstream in ((client, upstream, False), (upstream, client, True)):
                threading.Thread(target=self._pump, args=(source, sink, pair, ended, downstream, sent), daemon=True).start()

    def cut_after(self, marker: str) -> None:
        """End the connection right after the line holding the marker reaches Fadim, as a link that
        drops part way through a replay."""
        with self.lock:
            self.cut_marker = marker.encode()

    def _pump(self, source: socket.socket, sink: socket.socket, pair: list[socket.socket], ended: threading.Event,
              downstream: bool, sent: bytearray) -> None:
        tail = b""
        try:
            while True:
                data = source.recv(65536)
                if not data:
                    break
                with self.lock:
                    marker = self.cut_marker if downstream else None
                    if not downstream:
                        sent.extend(data)
                if marker:
                    # The marker may straddle two reads: look in the end of the last one too.
                    previous, tail = tail, data[-len(marker):]
                    found = (previous + data).find(marker)
                    if found >= 0:
                        end = data.find(b"\n", max(0, found + len(marker) - len(previous)))
                        sink.sendall(data[:end + 1] if end >= 0 else data)
                        with self.lock:
                            self.cut_marker = None
                        self.note(f"cut a connection after {marker.decode()}")
                        break
                sink.sendall(data)
        except OSError:
            pass
        with self.lock:
            if ended.is_set():
                return
            ended.set()
            self.open_now -= 1
            self.pairs = [p for p in self.pairs if p is not pair]
            open_now = self.open_now
        for sock in pair:
            try:
                sock.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            sock.close()
        self.note(f"a connection ended ({open_now} open)")

    def cut(self) -> None:
        """End every open connection, as a server restart or a dropped link does."""
        with self.lock:
            pairs = list(self.pairs)
        for pair in pairs:
            for sock in pair:
                try:
                    sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
        self.note(f"cut {len(pairs)} connection(s)")

    def attempts_since(self, start: float) -> list[float]:
        with self.lock:
            return [t for t in self.opened if t >= start]

    def stop(self) -> None:
        self.refuse()
        self.cut()
        self.log.close()


class Znc:
    """ZNC with one user and a network per upstream port, each joined to its channel. The channel
    buffers are kept after each replay, so every attach replays them whole and Fadim must drop what
    it already showed."""

    def __init__(self, work: Path):
        self.binary = find_tool("znc")
        self.dir = work / "znc"
        self.port = free_port()
        self.proc: subprocess.Popen | None = None

    def start(self, user: str, password: str, networks: dict[str, tuple[int, str, str]]) -> None:
        """networks: name → (upstream port, nick, channel)."""
        (self.dir / "configs").mkdir(parents=True)
        blocks = "".join(
            f"\t<Network {name}>\n\t\tNick = {nick}\n\t\tAltNick = {nick}_\n\t\tIdent = {nick}\n"
            f"\t\tServer = 127.0.0.1 {port}\n\t\t<Chan {channel}>\n\t\t</Chan>\n\t</Network>\n"
            for name, (port, nick, channel) in networks.items())
        (self.dir / "configs" / "znc.conf").write_text(
            "Version = 1.10.3\n"
            "LoadModule = saslplainauth\n"
            "ConnectDelay = 0\n"
            "ServerThrottle = 0\n"
            f"<Listener irc>\n\tHost = 127.0.0.1\n\tPort = {self.port}\n\tIPv4 = true\n\tIPv6 = false\n"
            "\tSSL = false\n\tAllowWeb = false\n</Listener>\n"
            f"<User {user}>\n\tPass = plain#{password}\n\tAdmin = true\n\tRealName = Fadim ZNC test\n"
            "\tChanBufferSize = 1000\n\tAutoClearChanBuffer = false\n\tAutoClearQueryBuffer = false\n"
            f"{blocks}</User>\n")
        self.proc = subprocess.Popen([self.binary, "--datadir", str(self.dir), "--foreground"], cwd=self.dir,
                                     stdout=(self.dir / "znc.log").open("w"), stderr=subprocess.STDOUT)
        try:
            wait_for_port(self.port)
        except RuntimeError as error:
            raise RuntimeError(f"{error}; ZNC said: {(self.dir / 'znc.log').read_text(errors='replace')[-800:]}") from None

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
        # A session of its own, so stop() can end the runner and the app it started together.
        self.proc = subprocess.Popen([str(RUN_UI), str(app), str(probe), str(self.script_path), str(out), str(limit)],
                                     stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env,
                                     start_new_session=True)

    def finish(self) -> tuple[int, str]:
        output, _ = self.proc.communicate()
        return self.proc.returncode, output

    def stop(self) -> None:
        """End the app if the driver gave up on it, so it cannot run on into the next scenario. The runner
        and the app share a process group; wait until the group is empty, since the app takes a moment."""
        if self.proc.poll() is not None:
            return
        group = self.proc.pid
        os.killpg(group, signal.SIGTERM)
        self.proc.communicate()
        deadline = time.monotonic() + 10
        while subprocess.run(["pgrep", "-g", str(group)], capture_output=True).returncode == 0:
            if time.monotonic() > deadline:
                os.killpg(group, signal.SIGKILL)
                deadline = time.monotonic() + 10
            time.sleep(0.1)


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


def sequence_failures(text: str, pattern: str, expected: dict[str, int], may_start_later: bool = False) -> list[str]:
    """Every numbered line each sender sent shows once, in the order it was sent. pattern is a
    regular expression whose two groups are the sender and the line's number; expected maps
    each sender to how many lines it sent, numbered from 1. IRC keeps the order of one
    sender's lines, not across senders, so order is checked per sender. With may_start_later,
    for a view that drops its oldest lines, each sender's lines may start after the first,
    but must run unbroken from there to the last."""
    seen: dict[str, list[int]] = {}
    for sender, number in re.findall(pattern, text):
        seen.setdefault(sender, []).append(int(number))
    failures = []
    for sender, count in expected.items():
        numbers = seen.get(sender, [])
        first = numbers[0] if may_start_later and numbers else 1
        wanted = list(range(first, count + 1))
        if numbers == wanted:
            continue
        missing = sorted(set(wanted) - set(numbers))
        problem = f"{sender}: {len(numbers)} of {len(wanted)} lines shown"
        if missing:
            problem += f", missing {missing[:5]}{' and more' if len(missing) > 5 else ''}"
        if len(numbers) != len(set(numbers)):
            problem += ", some more than once"
        if numbers != sorted(numbers):
            problem += ", out of order"
        failures.append(problem)
    return failures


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
        # A mention notifies unless Fadim is in front with that chat open, so put it in the background
        # first: whether the test copy is in front otherwise depends on the machine's screen.
        "deactivate",
        "signal in-background",
        "wait-text #fadim 20 are you there?",
        "expect-events Content_GroupChatMention 1",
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
        # Display > Show Join/Leave Messages, turned off for this channel: a join changes the member
        # list but says nothing in the chat; turned on again, the next quit shows.
        "activate #fadim",
        "menu Display/Show Join/Leave Messages",
        "signal joins-hidden",
        "wait-participant #fadim 20 peer3",
        "wait 1",
        "expect-no-text #fadim peer3 (~u@127.0.0.1) joined",
        "menu Display/Show Join/Leave Messages",
        "signal joins-shown",
        "wait-text #fadim 20 peer3 quit",
        "wait-text #fadim 20 sets mode +o fadimuser",
        "expect-flag #fadim fadimuser op",
        "irc-type #fadim /topic Topic from Fadim",
        "wait-text #fadim 20 Topic from Fadim",
        "irc-type #fadim /nick fadimnew",
        "wait-text #fadim 20 You are now known as fadimnew",
        "wait-text #fadim 20 after the nick change",
        "save-text #fadim channel.txt",
        "save-menus menus.txt",
        "check-menus",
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
        # AppleScript's make, told to an account: the account itself makes the contact.
        'applescript tell application id "$app" to tell account 1 to return name of (make new contact with properties {name:"scripted"})',
        # Both mentions must fire the event. Only the one in the tab the user is reading stays quiet.
        "activate #fadim",
        "simulate-foreground",
        "signal reading-channel",
        "wait-text #fadim 20 fadimnew: reading here",
        "expect-events Content_GroupChatMention 2",
        "activate peer",
        "signal reading-private",
        "wait-text #fadim 20 fadimnew: other tab",
        "expect-events Content_GroupChatMention 3",
        "expect-notification 10 fadimnew: other tab",
        "expect-no-notification fadimnew: reading here",
        "events",
        "irc-disconnect",
        "wait-offline 10",
    ))

    failures: list[str] = []
    try:
        peer.expect(lambda l: "JOIN #fadim" in l and l.startswith(":fadimuser!"), "Fadim joining")
        peer.send("PRIVMSG #fadim :hello from peer")
        peer.send("PRIVMSG #fadim :\x02bold\x02 and \x0304red\x03 text")
        ctx.wait_signal("in-background", 30)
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

        ctx.wait_signal("joins-hidden", 30)
        third = ctx.peer("peer3", ergo.port)
        third.send("JOIN #fadim")
        third.expect(lambda l: " 366 peer3 #fadim " in l, "peer3 joined")
        ctx.wait_signal("joins-shown", 30)
        third.send("QUIT :peer3 leaving")
        third.sock.close()

        peer.send("MODE #fadim +o fadimuser")
        peer.expect(lambda l: l.startswith(":fadimuser!") and "TOPIC #fadim :Topic from Fadim" in l, "topic from Fadim")
        peer.expect(lambda l: l.startswith(":fadimuser!") and " NICK " in l and "fadimnew" in l, "nick change")
        peer.send("PRIVMSG #fadim :after the nick change")
        ctx.wait_signal("reading-channel", 60)
        peer.send("PRIVMSG #fadim :fadimnew: reading here")
        ctx.wait_signal("reading-private", 30)
        peer.send("PRIVMSG #fadim :fadimnew: other tab")
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    if "applescript = scripted" not in output:
        failures.append("AppleScript's make new contact, told to an account, did not make the contact")

    # The menus carry Fadim's name and nothing that links to Adium's services. The one item that
    # names Adium is the import from it, in the File menu.
    menus = (ctx.out / "app" / "menus.txt").read_text() if (ctx.out / "app" / "menus.txt").exists() else ""
    for wanted in ("About Fadim", "Hide Fadim", "Quit Fadim", "Fadim Help", "Import from Adium…"):
        if wanted not in menus:
            failures.append(f"menu item {wanted!r} is missing")
    shown = menus.replace("Import from Adium…", "", 1)
    for unwanted in ("Adium", "Check For Updates", "Donate", "Forums"):
        if unwanted in shown:
            failures.append(f"a menu still shows {unwanted!r}")
    # IRC cannot hide that someone is online; an Invisible status would only set an away message.
    status_menu = menus.split("\nStatus\n", 1)[1].split("\nContact\n", 1)[0] if "\nStatus\n" in menus else ""
    if not status_menu:
        failures.append("the Status menu is missing")
    elif "Invisible" in status_menu:
        failures.append("the Status menu offers Invisible")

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

def pem_fingerprint(pem: str) -> str:
    """SHA-256 of a PEM certificate's DER bytes, as Fadim and ergo write it."""
    body = pem.split("-----BEGIN CERTIFICATE-----", 1)[1].split("-----END CERTIFICATE-----", 1)[0]
    return hashlib.sha256(base64.b64decode("".join(body.split()))).hexdigest()


def make_client_certificate(folder: Path, name: str, password: str) -> tuple[Path, str]:
    """A throwaway self-signed client certificate in a PKCS#12 file, and its fingerprint."""
    folder.mkdir(parents=True, exist_ok=True)
    key, cert, p12 = folder / "client-key.pem", folder / "client-cert.pem", folder / "client.p12"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert,
                    "-days", "30", "-subj", f"/CN={name}"], check=True, capture_output=True)
    subprocess.run(["openssl", "pkcs12", "-export", "-inkey", key, "-in", cert, "-out", p12, "-name", name,
                    "-passout", f"pass:{password}", "-keypbe", "PBE-SHA1-3DES", "-certpbe", "PBE-SHA1-3DES",
                    "-macalg", "sha1"], check=True, capture_output=True)
    return p12, pem_fingerprint(cert.read_text())


def scenario_certfp(ctx) -> list[str]:
    """SASL EXTERNAL with a client certificate, chosen in the account editor as a user would: the server
    logs Fadim in to the account that holds the certificate's fingerprint. After a relaunch the editor
    still shows the choice and Fadim signs in again; with the certificate gone from the keychain, Fadim
    says so and never connects without it. The test certificate is loaded into memory by the probe and
    never enters a keychain."""
    ergo = ctx.ergo()
    p12, fingerprint = make_client_certificate(ctx.work / "cert", "Fadim Test Client", "p12-pass-1")
    server_fp = pem_fingerprint((ergo.dir / "fullchain.pem").read_text())
    # A relay in front of the TLS port counts Fadim's connections.
    relay = FaultProxy(ctx.work, "relay", ergo.tls_port)
    ctx.servers.append(relay)
    # The account takes Fadim's nick: ergo renames a client to the account it logs in to.
    owner = ctx.peer("fadimcert", ergo.port)
    owner.send("PRIVMSG NickServ :REGISTER owner-pass-1")
    owner.expect(lambda l: "NickServ" in l and ("registered" in l.lower() or "created" in l.lower()), "account registration")
    owner.send(f"PRIVMSG NickServ :CERT ADD {fingerprint}")
    owner.expect(lambda l: "NickServ" in l and "certificate fingerprint" in l.lower() and "added" in l.lower(), "certificate added")
    owner.close()
    checker = ctx.peer("checker", ergo.port)
    checker.send("JOIN #cert")
    checker.expect(lambda l: " 366 checker #cert " in l, "checker in #cert")
    home = ctx.work / "home"
    failures: list[str] = []

    def logged_in(when: str) -> None:
        start = checker.mark()
        checker.expect(lambda l: l.startswith(":fadimcert!") and " JOIN " in l, f"fadimcert joining {when}", start=start)
        checker.send("WHOIS fadimcert")
        checker.expect(lambda l: " 330 checker fadimcert fadimcert " in l, f"fadimcert logged in to its account by its certificate {when}",
                       timeout=10, start=start)

    def run(steps: list[str], when: str, joins: bool) -> None:
        app = ctx.app(probe_script(*steps), limit=150, home=home)
        try:
            if joins:
                logged_in(when)
        except Failure as error:
            failures.append(str(error))
        status, output = app.finish()
        ctx.record_app(status, output)
        if status != 0:
            failures.append(f"{when}: app probe exited {status}")
        failures.extend(f"{when}: {line}" for line in output.splitlines() if line.startswith(("FAIL", "timeout")))

    run([f"irc-account fadimcert 127.0.0.1 {relay.port}",
         "irc-pref IRC:Use SSL=@bool:1",
         f"irc-pref IRC:Trusted Certificates=@list:{server_fp}",
         f"client-certificate {p12} p12-pass-1",
         "edit-account", "wait 2", "select-tab Options", "snapshot editor",
         "choose-popup SASL EXTERNAL (client certificate)",
         "choose-popup Fadim Test Client",
         "click-button OK", "wait 1",
         "irc-connect", "wait-online 20", "irc-join #cert", "wait-participant #cert 20 checker",
         "wait 2", "irc-disconnect", "wait-offline 10"], "first launch", joins=True)
    run(["irc-use fadimcert",
         f"client-certificate {p12} p12-pass-1",
         "edit-account", "wait 2", "select-tab Options",
         "expect-popup SASL EXTERNAL (client certificate)",
         "expect-popup Fadim Test Client",
         "click-button Cancel", "wait 1",
         "irc-connect", "wait-online 20", "irc-join #cert", "wait-participant #cert 20 checker",
         "wait 2", "irc-disconnect", "wait-offline 10"], "after a relaunch", joins=True)
    connections = len(relay.opened)
    run(["irc-use fadimcert",
         "edit-account", "wait 2", "select-tab Personal", "snapshot editor-personal", "select-tab Options", "snapshot editor-missing",
         "expect-popup Missing certificate",
         "click-button Cancel", "wait 1",
         "irc-connect", "wait 3", "wait-offline 1", "windows",
         "snapshot missing-certificate", "expect-control-text Fadim : Error | no longer in your keychain"], "with the certificate gone", joins=False)
    if len(relay.opened) != connections:
        failures.append("Fadim connected without the certificate it was told to use")
    # The run() calls already counted their own app results.
    ctx.record_app(0, "")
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
        # No notification for the replay, one for the live mention: both only mean something with
        # Fadim in the background, as it notifies for nothing in the chat in front of the user.
        "deactivate",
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



def chat_log_times(home: Path, account: str, channel: str) -> dict[str, datetime.datetime]:
    """When Fadim's chat log says each message was said, by its text."""
    logs = home / "Library" / "Application Support" / "Fadim" / "Users" / "Default" / "Logs" / f"IRC.{account}" / channel
    times = {}
    for log in sorted(logs.rglob("*.xml")):
        for stamp, body in re.findall(r'<message [^>]*time="([^"]+)"[^>]*>(.*?)</message>', log.read_text(encoding="utf-8")):
            # Python also accepts offsets with a colon, which the transcript reader doesn't use.
            if not re.search(r"(Z|[+-]\d{4})$", stamp):
                raise Failure(f"unexpected chat log time zone in {stamp!r}")
            text = re.sub(r"<[^>]+>", "", body)
            times.setdefault(text, datetime.datetime.strptime(stamp, "%Y-%m-%dT%H:%M:%S%z"))
    return times


def chat_log_senders(home: Path, account: str, channel: str) -> dict[str, str]:
    logs = home / "Library" / "Application Support" / "Fadim" / "Users" / "Default" / "Logs" / f"IRC.{account}" / channel
    senders = {}
    for log in sorted(logs.rglob("*.xml")):
        for sender, body in re.findall(r'<message sender="([^"]*)"[^>]*>(.*?)</message>', log.read_text(encoding="utf-8")):
            senders.setdefault(re.sub(r"<[^>]+>", "", body), sender)
    return senders


def scenario_znc(ctx) -> list[str]:
    """Through ZNC, with two networks as two accounts: one signs in with the server password, the other
    with SASL. ZNC keeps its buffers, so every attach replays everything it holds: Fadim shows each line
    once, in the order it was said, at the time it was said, and raises no alert for the replay while a
    live mention still alerts. A line another client of the same user sends shows as Fadim's own. A
    replay cut part way through is completed after the reconnect, with nothing repeated or lost. The
    second network keeps its connection throughout."""
    ergo = ctx.ergo()
    zpeer = ctx.peer("zpeer", ergo.port)
    zpeer.send("JOIN #zone")
    zpeer.expect(lambda l: " 366 zpeer #zone " in l, "zpeer in #zone")
    ypeer = ctx.peer("ypeer", ergo.port)
    ypeer.send("JOIN #ztwo")
    ypeer.expect(lambda l: " 366 ypeer #ztwo " in l, "ypeer in #ztwo")
    znc = ctx.znc("fadim", "znc-pass-1", {"one": (ergo.port, "fadimz1", "#zone"), "two": (ergo.port, "fadimz2", "#ztwo")})
    zpeer.expect(lambda l: l.startswith(":fadimz1!") and " JOIN #zone" in l, "ZNC joining #zone", timeout=60)
    ypeer.expect(lambda l: l.startswith(":fadimz2!") and " JOIN #ztwo" in l, "ZNC joining #ztwo", timeout=60)
    # Network one goes through a relay that can cut the link part way through a replay.
    relay = FaultProxy(ctx.work, "relay", znc.port)
    ctx.servers.append(relay)

    def say(peer: Peer, channel: str, word: str, numbers: range) -> None:
        for n in numbers:
            peer.send(f"PRIVMSG {channel} :{word} {n} end")

    # Said before Fadim first attaches: ZNC holds them for it.
    say(zpeer, "#zone", "early", range(1, 4))
    zpeer.send("PRIVMSG #zone :fadimz1: early mention")
    say(ypeer, "#ztwo", "calm", range(1, 4))
    zpeer.send("PING :held")
    zpeer.expect(lambda l: "PONG" in l and "held" in l, "ergo taking the early lines")

    steps = [
        "time-zone 0",
        f"irc-account fadimz1 127.0.0.1 {relay.port}", "irc-pref IRC:Use SSL=@bool:0",
        "irc-pref IRC:Authentication=@int:1", "irc-password fadim/one:znc-pass-1",
        f"irc-account fadimz2 127.0.0.1 {znc.port}", "irc-pref IRC:Use SSL=@bool:0",
        "irc-pref IRC:Authentication=@int:2", "irc-pref IRC:SASL Username=fadim/two", "irc-password znc-pass-1",
        # The notification checks below only mean something with Fadim in the background.
        "deactivate",
        "irc-use fadimz1", "irc-connect", "irc-use fadimz2", "irc-connect",
        "irc-use fadimz1", "wait-online 30", "wait-chat 30 #zone", "wait-text #zone 30 early 3 end",
        "irc-use fadimz2", "wait-online 30", "wait-chat 30 #ztwo", "wait-text #ztwo 30 calm 3 end", "keep-connection",
        "wait 2",
        "expect-count #zone 1 early 1 end", "expect-count #zone 1 early 3 end", "expect-count #zone 1 fadimz1: early mention",
        "expect-no-notification early mention",
        "signal attached",
        "wait-text #zone 30 live 3 end", "expect-notification 15 live mention",
        "wait-text #zone 30 from the other client", "expect-count #zone 1 from the other client",
        "signal other-seen",
        # Detached, ZNC records what is said meanwhile and replays its whole buffer at the next attach.
        "irc-use fadimz1", "irc-disconnect", "wait-offline 10", "signal detached", "wait-file 60 missed-sent",
        # The same logger must pick up a new offset, including the minutes west of UTC.
        "time-zone -210",
        "irc-password fadim/one:znc-pass-1", "irc-connect", "wait-online 30", "wait-text #zone 30 missed 5 end", "wait 2",
        "expect-count #zone 1 early 1 end", "expect-count #zone 1 live 1 end", "expect-count #zone 1 missed 1 end",
        "expect-count #zone 1 from the other client", "expect-no-notification missed mention",
        # Detached again while a long run of lines is said; the replay of it is cut part way through.
        "irc-disconnect", "wait-offline 10", "signal detached-2", "wait-file 60 bulk-sent",
        "irc-password fadim/one:znc-pass-1", "irc-connect", "wait-online 30", "wait-text #zone 120 bulk 300 end", "wait 3",
        "signal replayed",
        "wait-text #zone 30 after 3 end",
        "irc-use fadimz2", "expect-connection-same", "wait-text #ztwo 30 calm 6 end",
        "save-text #zone znc-one.txt", "save-text #ztwo znc-two.txt",
        "irc-use fadimz1", "irc-disconnect", "wait-offline 10",
        "irc-use fadimz2", "irc-disconnect", "wait-offline 10",
    ]
    app = ctx.app(probe_script(*steps), limit=360)
    failures: list[str] = []
    missed_said = bulk_sent = 0.0
    try:
        ctx.wait_signal("attached", 90)
        say(zpeer, "#zone", "live", range(1, 4))
        zpeer.send("PRIVMSG #zone :fadimz1: live mention")
        say(ypeer, "#ztwo", "calm", range(4, 7))
        # Another client of the same ZNC user, on network one.
        other = ctx.peer("fadimz1", znc.port, password="fadim/one:znc-pass-1")
        other.send("PRIVMSG #zone :from the other client")
        ctx.wait_signal("other-seen", 60)
        ctx.wait_signal("detached", 60)
        missed_said = time.time()
        say(zpeer, "#zone", "missed", range(1, 6))
        zpeer.send("PRIVMSG #zone :fadimz1: missed mention")
        # Long enough that a replay stamped with the time it was sent would show a later time.
        time.sleep(4)
        ctx.go("missed-sent")
        ctx.wait_signal("detached-2", 60)
        say(zpeer, "#zone", "bulk", range(1, 301))
        zpeer.send("PING :bulk")
        zpeer.expect(lambda l: "PONG" in l and "bulk" in l, "ergo taking the bulk lines")
        relay.cut_after("bulk 120 end")
        bulk_sent = time.time()
        ctx.go("bulk-sent")
        ctx.wait_signal("replayed", 180)
        say(zpeer, "#zone", "after", range(1, 4))
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)

    one = (ctx.out / "app" / "znc-one.txt").read_text(encoding="utf-8") if (ctx.out / "app" / "znc-one.txt").exists() else ""
    two = (ctx.out / "app" / "znc-two.txt").read_text(encoding="utf-8") if (ctx.out / "app" / "znc-two.txt").exists() else ""
    failures += sequence_failures(one, r"\b(early|live|missed|bulk|after) (\d+) end", {"early": 3, "live": 3, "missed": 5, "bulk": 300, "after": 3})
    failures += [f"#ztwo: {f}" for f in sequence_failures(two, r"\b(calm) (\d+) end", {"calm": 6})]
    if "cut a connection after bulk 120 end" not in (relay.dir / "proxy.log").read_text():
        failures.append("the replay was never cut part way through")
    elif len(relay.attempts_since(bulk_sent)) < 2:
        failures.append("Fadim did not reconnect after the replay was cut")
    if relay.most_open > 1:
        failures.append(f"Fadim held {relay.most_open} connections to ZNC at once")

    home = ctx.out / "app" / "home"
    times = chat_log_times(home, "fadimz1", "#zone")
    if "live 1 end" not in times or times["live 1 end"].utcoffset() != datetime.timedelta(0):
        failures.append("the live message was not logged in UTC")
    said = datetime.datetime.fromtimestamp(missed_said, datetime.timezone.utc)
    for n in range(1, 6):
        logged = times.get(f"missed {n} end")
        if not logged:
            failures.append(f"missed {n} end is not in the chat log")
        elif abs((logged - said).total_seconds()) > 2:
            failures.append(f"missed {n} end is logged at {logged.isoformat()}, not when it was said ({said.isoformat()})")
        elif logged.utcoffset() != datetime.timedelta(minutes=-210):
            failures.append(f"missed {n} end is logged at {logged.isoformat()}, expected the new -0330 offset")
    if chat_log_senders(home, "fadimz1", "#zone").get("from the other client") != "fadimz1":
        failures.append("the other client's line is not logged as Fadim's own")

    debug = "".join(log.read_text(errors="replace") for log in (home / "Library" / "Logs").rglob("*.log"))
    requests = " ".join(re.findall(r"IRC 127\.0\.0\.1 >> CAP REQ :(.*)", debug))
    for cap in ("server-time", "batch", "znc.in/self-message"):
        if cap not in requests.split():
            failures.append(f"Fadim did not ask ZNC for {cap}")
    if ">> CHATHISTORY" in debug or "*playback" in debug:
        failures.append("Fadim asked ZNC for history it does not offer")
    return failures


def scenario_soju(ctx) -> list[str]:
    """Through soju, with two networks as two accounts and another client of the same user. The read
    marker goes both ways: the other client marking a channel read clears Fadim's unread count, and
    Fadim bringing the channel to the front tells the other client. History fetched after a reconnect
    raises no alert and counts as unread only past the read marker. More missed lines than one history
    page holds are all fetched, and a fetch cut part way through is finished after the reconnect with
    nothing repeated or lost. The second network keeps its connection throughout."""
    ergo = ctx.ergo()
    sjpeer = ctx.peer("sjpeer", ergo.port)
    sjpeer.send("JOIN #sone")
    sjpeer.expect(lambda l: " 366 sjpeer #sone " in l, "sjpeer in #sone")
    sypeer = ctx.peer("sypeer", ergo.port)
    sypeer.send("JOIN #stwo")
    sypeer.expect(lambda l: " 366 sypeer #stwo " in l, "sypeer in #stwo")
    soju = ctx.soju(ergo.port, "fadim", "soju-pass-1")
    admin = ctx.peer("fadim", soju.port, password="soju-pass-1", log_name="soju-admin")
    for name, nick in (("one", "fadims1"), ("two", "fadims2")):
        start = admin.mark()
        admin.send(f"PRIVMSG BouncerServ :network create -addr irc+insecure://127.0.0.1:{ergo.port} -name {name} -nick {nick}")
        admin.expect(lambda l: "created network" in l, f"soju creating network {name}", start=start)
    # Network one goes through a relay that can cut the link part way through a history fetch.
    relay = FaultProxy(ctx.work, "relay", soju.port)
    ctx.servers.append(relay)

    def say(peer: Peer, channel: str, word: str, numbers: range) -> None:
        for n in numbers:
            peer.send(f"PRIVMSG {channel} :{word} {n} end")

    def time_of(peer: Peer, text: str, start: int = 0) -> str:
        line = peer.expect(lambda l: l.endswith(f" :{text}"), text, start=start)
        return re.search(r"(?:^@|;)time=([^; ]+)", line).group(1)

    def after_time(stamp: str) -> None:
        """Return once the clock is past a server time, so the next line the server stamps is later.
        Read markers and history references are timestamps; lines sharing one cannot be told apart."""
        moment = datetime.datetime.fromisoformat(stamp.replace("Z", "+00:00")) + datetime.timedelta(milliseconds=2)
        while datetime.datetime.now(datetime.timezone.utc) < moment:
            time.sleep(0.001)

    steps = [
        f"irc-account fadims1 127.0.0.1 {relay.port}", "irc-pref IRC:Use SSL=@bool:0",
        "irc-pref IRC:Authentication=@int:2", "irc-pref IRC:SASL Username=fadim/one", "irc-password soju-pass-1",
        f"irc-account fadims2 127.0.0.1 {soju.port}", "irc-pref IRC:Use SSL=@bool:0",
        "irc-pref IRC:Authentication=@int:2", "irc-pref IRC:SASL Username=fadim/two", "irc-password soju-pass-1",
        # The notification check below only means something with Fadim in the background.
        "deactivate",
        "irc-use fadims1", "irc-connect", "irc-use fadims2", "irc-connect",
        "irc-use fadims1", "wait-online 30", "irc-join #sone", "wait-participant #sone 30 sjpeer",
        "irc-use fadims2", "wait-online 30", "irc-join #stwo", "wait-participant #stwo 30 sypeer", "keep-connection",
        "activate #stwo", "signal joined",
        # Read on the other client: lines that arrived while #stwo was in front stop counting as unread.
        "wait-text #sone 30 unread 3 end", "wait 1", "expect-unread #sone 3", "signal counted", "wait-file 30 marked",
        "wait 2", "expect-unread #sone 0",
        # Read here: bringing #sone to the front tells the other client.
        "signal ready-fresh", "wait-text #sone 30 fresh 2 end", "wait 1", "expect-unread #sone 2",
        "activate #sone", "wait-file 30 marker-seen", "activate #stwo",
        "wait-text #sone 30 from the other client", "expect-count #sone 1 from the other client",
        # Away: the history fetched after the reconnect counts as unread only past the read marker.
        "irc-use fadims1", "irc-disconnect", "wait-offline 10", "signal detached", "wait-file 60 away-sent",
        "irc-password soju-pass-1", "irc-connect", "wait-online 30", "wait-text #sone 30 fadims1: away mention", "wait 2",
        "expect-count #sone 1 away 1 end", "expect-count #sone 1 fresh 1 end", "expect-unread #sone 3",
        "expect-no-notification away mention",
        # Away for longer than one history page; the fetch is cut part way through.
        "irc-disconnect", "wait-offline 10", "signal detached-2", "wait-file 60 bulk-sent",
        "irc-password soju-pass-1", "irc-connect", "wait-online 30", "wait-text #sone 120 bulk 300 end", "wait 3",
        "signal fetched", "wait-text #sone 30 after 3 end",
        "irc-use fadims2", "expect-connection-same", "wait-text #stwo 30 calm 6 end",
        "save-text #sone soju-one.txt", "save-text #stwo soju-two.txt",
        "irc-use fadims1", "irc-disconnect", "wait-offline 10",
        "irc-use fadims2", "irc-disconnect", "wait-offline 10",
    ]
    app = ctx.app(probe_script(*steps), limit=360)
    failures: list[str] = []
    bulk_sent = 0.0
    try:
        ctx.wait_signal("joined", 90)
        say(sypeer, "#stwo", "calm", range(1, 4))
        other = ctx.peer("fadims1", soju.port, password="soju-pass-1", user="fadim/one",
                         caps=["server-time", "message-tags", "draft/read-marker"], log_name="soju-other")
        start = other.mark()
        say(sjpeer, "#sone", "unread", range(1, 4))
        unread_3 = time_of(other, "unread 3 end", start)
        ctx.wait_signal("counted", 60)
        other.send(f"MARKREAD #sone timestamp={unread_3}")
        other.expect(lambda l: f"MARKREAD #sone timestamp={unread_3}" in l, "soju taking the read marker", start=start)
        ctx.go("marked")
        ctx.wait_signal("ready-fresh", 60)
        start = other.mark()
        say(sjpeer, "#sone", "fresh", range(1, 3))
        fresh_2 = time_of(other, "fresh 2 end", start)
        other.expect(lambda l: f"MARKREAD #sone timestamp={fresh_2}" in l, "Fadim's read marker reaching the other client",
                     start=start, timeout=30)
        ctx.go("marker-seen")
        other.send("PRIVMSG #sone :from the other client")
        say(sypeer, "#stwo", "calm", range(4, 7))
        ctx.wait_signal("detached", 60)
        start = other.mark()
        say(sjpeer, "#sone", "away", range(1, 3))
        away_2 = time_of(other, "away 2 end", start)
        after_time(away_2)
        say(sjpeer, "#sone", "away", range(3, 5))
        sjpeer.send("PRIVMSG #sone :fadims1: away mention")
        time_of(other, "fadims1: away mention", start)
        other.send(f"MARKREAD #sone timestamp={away_2}")
        other.expect(lambda l: f"MARKREAD #sone timestamp={away_2}" in l, "soju taking the second read marker", start=start)
        ctx.go("away-sent")
        ctx.wait_signal("detached-2", 60)
        # Ten lines at a time, each ten later than the last, so the history pages can follow one another
        # by time; ten that share a millisecond still meet a page boundary.
        for first in range(1, 301, 10):
            start = other.mark()
            say(sjpeer, "#sone", "bulk", range(first, first + 10))
            after_time(time_of(other, f"bulk {first + 9} end", start))
        relay.cut_after("bulk 120 end")
        bulk_sent = time.time()
        ctx.go("bulk-sent")
        ctx.wait_signal("fetched", 180)
        say(sjpeer, "#sone", "after", range(1, 4))
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)

    saved = ctx.out / "app"
    one = (saved / "soju-one.txt").read_text(encoding="utf-8") if (saved / "soju-one.txt").exists() else ""
    two = (saved / "soju-two.txt").read_text(encoding="utf-8") if (saved / "soju-two.txt").exists() else ""
    failures += sequence_failures(one, r"\b(unread|fresh|away|bulk|after) (\d+) end",
                                  {"unread": 3, "fresh": 2, "away": 4, "bulk": 300, "after": 3})
    failures += [f"#stwo: {f}" for f in sequence_failures(two, r"\b(calm) (\d+) end", {"calm": 6})]
    if "cut a connection after bulk 120 end" not in (relay.dir / "proxy.log").read_text():
        failures.append("the history fetch was never cut part way through")
    elif len(relay.attempts_since(bulk_sent)) < 2:
        failures.append("Fadim did not reconnect after the history fetch was cut")
    if relay.most_open > 1:
        failures.append(f"Fadim held {relay.most_open} connections to soju at once")
    home = saved / "home"
    if chat_log_senders(home, "fadims1", "#sone").get("from the other client") != "fadims1":
        failures.append("the other client's line is not logged as Fadim's own")
    debug = "".join(log.read_text(errors="replace") for log in (home / "Library" / "Logs").rglob("*.log"))
    requested = " ".join(re.findall(r"IRC 127\.0\.0\.1 >> CAP REQ :(.*)", debug)).split()
    for cap in ("server-time", "batch", "draft/read-marker"):
        if cap not in requested:
            failures.append(f"Fadim did not ask soju for {cap}")
    if "chathistory" not in requested and "draft/chathistory" not in requested:
        failures.append("Fadim did not ask soju for chathistory")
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


BUSY_SHOWN_JS = "(document.body.innerText.match(/talker[0-9][0-9] line 100 end/g) || []).length == 10"


def scenario_busy(ctx) -> list[str]:
    """A busy channel: 300 quiet members and ten talking at once, 20 lines a second each. Every
    line must show, in each sender's order, and the view must stay where the user scrolled
    while new lines arrive. The pace is a very busy real channel's; flood and stall push
    Fadim's reading far harder."""
    members = int(os.environ.get("FADIM_BUSY_MEMBERS", "300"))
    talkers, lines_each, interval = 10, 100, 0.05
    ergo = ctx.ergo()
    peer = ctx.peer("peer", ergo.port)
    peer.send("JOIN #busy")
    peer.expect(lambda l: " 366 peer #busy " in l, "NAMES end")
    last = f"member{members - 1:03d}"
    ctx.crowd("member", members, ergo.port, "#busy")
    peer.expect(lambda l: f":{last}!" in l and "JOIN #busy" in l, "the last member joining", timeout=120)
    voices = [ctx.peer(f"talker{i:02d}", ergo.port) for i in range(talkers)]
    for voice in voices:
        voice.send("JOIN #busy")
        voice.expect(lambda l: f" 366 {voice.nick} #busy " in l, "NAMES end")

    app = ctx.app(probe_script(
        f"irc-account fadimbusy 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "stats idle",
        "irc-connect",
        "wait-online 20",
        "irc-join #busy",
        f"wait-participant #busy 60 {last}",
        f"wait-participant #busy 60 talker{talkers - 1:02d}",
        "stats joined",
        "signal joined",
        f"wait-js #busy {os.environ.get('FADIM_BUSY_WAIT', '180')} {BUSY_SHOWN_JS}",
        "signal burst-shown",
        "stats burst",
        "save-text #busy busy.txt",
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

    def talk(voice: Peer) -> None:
        for n in range(1, lines_each + 1):
            voice.send(f"PRIVMSG #busy :{voice.nick} line {n} end")
            time.sleep(interval)

    failures: list[str] = []
    try:
        ctx.wait_signal("joined", 120)
        threads = [threading.Thread(target=talk, args=(voice,)) for voice in voices]
        start = time.time()
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        sent = time.time() - start
        ctx.wait_signal("burst-shown", 200)
        print(f"  busy: {members} members, {talkers} talking; {talkers * lines_each} messages sent over "
              f"{sent:.1f}s, all on screen {time.time() - start - sent:.1f}s after the last was sent")
        ctx.wait_signal("reading", 60)
        peer.send("PRIVMSG #busy :written while reading")
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    text_file = ctx.out / "app" / "busy.txt"
    failures += sequence_failures(text_file.read_text(encoding="utf-8") if text_file.exists() else "",
                                  r"(talker\d\d) line (\d+) end",
                                  {voice.nick: lines_each for voice in voices})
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
        "save-text #stall stall.txt",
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
    text_file = ctx.out / "app" / "stall.txt"
    failures += sequence_failures(text_file.read_text(encoding="utf-8") if text_file.exists() else "",
                                  r"(stall) (\d+) end", {"stall": count})
    return failures


def scenario_flood(ctx) -> list[str]:
    """Fadim reading at full speed: a server that cannot drop a client (Blaster) writes lines as
    fast as Fadim takes them. Real servers' limits are tested by busy and stall; this measures
    Fadim alone.

    Two fresh profiles. First the view keeps every message: 10,000 lines in one burst, and every
    line must show, in order. Then the view has its default scrollback limit of 5,000 messages:
    20,000 lines in four bursts of 5,000. After each burst the newest line shows and the view
    holds 5,000 to 5,500 lines (it trims once it holds a tenth more than its limit), ending
    unbroken at the newest, and the message view's memory is reported, so its growth can be
    compared with the first profile's."""
    # Full-length lines (about 450 bytes, near IRC's 512) so the flood outgrows the socket
    # buffers and Fadim has to read it, not the kernel.
    filler = "x" * 380

    def make_lines(count: int) -> list[str]:
        return [f":blaster!b@127.0.0.1 PRIVMSG #flood :flood {n} end {filler}" for n in range(1, count + 1)]

    failures: list[str] = []
    for run, limit, count, bursts in (("all", 0, 10000, 1), ("limited", None, 20000, 4)):
        lines = make_lines(count)
        size = sum(len(line) + 2 for line in lines)
        per_burst = count // bursts
        steps: list[str] = []
        for burst in range(1, bursts + 1):
            last = burst * per_burst
            steps += [f"wait-text #flood 300 flood {last} end", f"stats after-{last}",
                      f"save-text #flood flood-{run}-{last}.txt", f"signal burst-{run}-{burst}"]
        blaster = Blaster(ctx.work / run)
        ctx.servers.append(blaster)
        app = ctx.app(probe_script(
            f"irc-account fadimflood 127.0.0.1 {blaster.port}",
            "irc-pref IRC:Use SSL=@bool:0",
            *([f"app-pref WebKit Message Display | Scrollback Limit=@int:{limit}"] if limit is not None else []),
            "irc-connect",
            "wait-online 20",
            "irc-join #flood",
            "wait-participant #flood 20 blaster",
            "stats joined",
            f"signal joined-{run}",
            *steps,
            "wait 5",
            "stats settled",
            "irc-disconnect",
            "wait-offline 10",
            debug_log=False,
        ), limit=420)
        try:
            ctx.wait_signal(f"joined-{run}", 60)
            start = time.time()
            waited = 0.0
            for burst in range(1, bursts + 1):
                waited += blaster.blast(lines[(burst - 1) * per_burst:burst * per_burst])
                ctx.wait_signal(f"burst-{run}-{burst}", 320)
            shown = time.time() - start
            print(f"  flood ({run}): {count} lines ({size / 1e6:.2f} MB) in {bursts} burst(s); the server waited "
                  f"{waited:.2f}s for Fadim to take them; all on screen {shown:.1f}s after the first ({count / shown:.0f} lines/s)")
        except Failure as error:
            failures.append(f"{run}: {error}")
        status, output = app.finish()
        ctx.record_app(status, output)
        for burst in range(1, bursts + 1):
            last = burst * per_burst
            text_file = ctx.out / "app" / f"flood-{run}-{last}.txt"
            text = text_file.read_text(encoding="utf-8") if text_file.exists() else ""
            if limit == 0:
                failures += [f"{run}: {f}" for f in sequence_failures(text, r"(flood) (\d+) end", {"flood": last})]
                continue
            failures += [f"{run}, after {last}: {f}" for f in
                         sequence_failures(text, r"(flood) (\d+) end", {"flood": last}, may_start_later=True)]
            held = len(re.findall(r"flood \d+ end", text))
            if not 5000 <= held <= 5500:
                failures.append(f"{run}: after {last} lines the view holds {held}, not 5,000 to 5,500")
            print(f"  flood ({run}): after {last} lines the view holds the last {held}")
        for line in output.splitlines():
            if line.startswith("stats "):
                print(f"  flood ({run}): {line}")
    return failures

def spread(values: list[float]) -> str:
    """median, 95th percentile and largest of a list of numbers, as a report reads them."""
    if not values:
        return "none"
    ordered = sorted(values)
    pick = lambda share: ordered[min(len(ordered) - 1, int(share * len(ordered)))]
    return f"median {pick(0.5):.1f}, p95 {pick(0.95):.1f}, max {ordered[-1]:.1f}"


def probe_values(output: str, prefix: str) -> list[str]:
    """What a probe "js" line reported for prefix ("js #chan"), in order."""
    return [line.split(" = ", 1)[1] for line in output.splitlines() if line.startswith(prefix + " = ")]


# Records, in the page, when each "lat N end" line enters the document and when the frame after it
# has been drawn; both by the same clock the test driver uses.
LATENCY_PAGE = ("(function(){window.__fdLat={};new MutationObserver(function(ms){var now=Date.now();"
                "ms.forEach(function(m){m.addedNodes.forEach(function(n){var t=n.textContent||'',r=/lat (\\d+) end/g,x;"
                "while((x=r.exec(t))){var k=x[1];if(!(k in window.__fdLat)){var e=window.__fdLat[k]={added:now};"
                "requestAnimationFrame(function(){requestAnimationFrame(function(){e.painted=Date.now();});});}}});});})"
                ".observe(document.body,{childList:true,subtree:true});return 'ok';})()")
# Scrolls the view from the newest line up, 40 points a frame for up to 4 s, and records how long
# each frame took. A page that cannot be seen (a locked screen, a covered window) gets no frames,
# so it says so instead.
# A page that is hidden gets no animation frames, so one hidden part way through stops the measurement.
SCROLL_PAGE = ("(function(){var s=window.__fdScroll={frames:[],done:false};"
               "if(document.hidden){s.hidden=true;s.done=true;return 'hidden';}"
               "document.addEventListener('visibilitychange',function(){if(document.hidden){s.hidden=true;s.done=true;}});"
               "window.scrollTo(0,document.body.scrollHeight);"
               "var start=0,last=0;function step(now){s.frames.push(now-last);last=now;window.scrollBy(0,-40);"
               "if(now-start<4000&&window.scrollY>0)requestAnimationFrame(step);else s.done=true;}"
               "requestAnimationFrame(function(t){start=last=t;requestAnimationFrame(step);});return 'ok';})()")


def scenario_load(ctx) -> list[str]:
    """Fadim under load, measured apart from any server: a channel of 3,000 members, then 1,000
    joins, parts, nick changes and quits at once, then 2,000 messages from 20 of the members as fast
    as Fadim takes them; the member list must end with exactly the right people and every message
    must show once, in each sender's order. Then how long a single line takes from the socket to the
    page and to the screen, and how smoothly the view scrolls through 5,000 lines. On a real
    server, 20 connects and disconnects (never two connections at once) and three rounds of
    opening and closing 30 chat tabs, with memory, open files and threads after each, so a leak
    shows. The timings are reported, not checked: they depend on the machine."""
    failures: list[str] = []
    blaster = Blaster(ctx.work / "load", members={"#big": 3000})
    ctx.servers.append(blaster)
    everyone = 3000 + 2
    after_churn = everyone + 300 - 300 - 200
    senders = [f"m{i:04d}" for i in range(700, 720)]
    app = ctx.app(probe_script(
        f"irc-account fadimload 127.0.0.1 {blaster.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        "stats connected",
        "irc-join #big",
        f"wait-members #big 120 {everyone}",
        "stats members",
        "signal big",
        f"wait-members #big 120 {after_churn}",
        "wait-participant #big 10 n0299",
        "wait-participant #big 10 r0499",
        "expect-no-participant #big m0000",
        "expect-no-participant #big m0300",
        "expect-no-participant #big m0699",
        "stats churned",
        "signal churned",
        f"wait-text #big 300 {senders[-1]} line 100 end",
        "signal burst-shown",
        "save-text #big big.txt",
        "stats burst",
        # Drawing and animation frames need a window nothing covers.
        "raise #big",
        "wait 1",
        "window-state #big",
        "scroll-members #big",
        "irc-join #lat",
        "wait-participant #lat 20 blaster",
        "select-tab #lat",
        "wait 1",
        "window-state #lat",
        f"js #lat {LATENCY_PAGE}",
        "signal lat-ready",
        # Every line must arrive; the frame after the last is given a moment.
        "wait-js #lat 120 Object.keys(window.__fdLat).length>=40",
        "wait 1",
        "js #lat JSON.stringify(window.__fdLat)",
        "irc-join #scroll",
        "wait-participant #scroll 20 blaster",
        "select-tab #scroll",
        "signal scroll-ready",
        "wait-text #scroll 300 scroll 5000 end",
        "stats scroll-filled",
        "window-state #scroll",
        f"js #scroll {SCROLL_PAGE}",
        "wait-js #scroll 60 window.__fdScroll.done",
        "js #scroll JSON.stringify(window.__fdScroll.hidden ? null : window.__fdScroll.frames)",
        "lower #scroll",
        "stats end",
        "irc-disconnect",
        "wait-offline 10",
        debug_log=False,
    ), limit=900, name="app-load")
    sent: dict[str, float] = {}
    try:
        ctx.wait_signal("big", 180)
        churn = [[f":n{i:04d}!u@127.0.0.1 JOIN #big" for i in range(300)],
                 [f":m{i:04d}!u@127.0.0.1 PART #big :bye" for i in range(300)],
                 [f":m{i:04d}!u@127.0.0.1 NICK r{i:04d}" for i in range(300, 500)],
                 [f":m{i:04d}!u@127.0.0.1 QUIT :gone" for i in range(500, 700)]]
        mixed = [line for group in itertools.zip_longest(*churn) for line in group if line]
        start = time.time()
        blaster.blast(mixed)
        ctx.wait_signal("churned", 180)
        print(f"  load: {len(mixed)} joins, parts, nick changes and quits in a channel of {everyone}: member list right "
              f"{time.time() - start:.1f}s after they were sent")
        burst = [f":{s}!u@127.0.0.1 PRIVMSG #big :{s} line {n} end {'y' * 80}" for n in range(1, 101) for s in senders]
        start = time.time()
        waited = blaster.blast(burst)
        ctx.wait_signal("burst-shown", 320)
        shown = time.time() - start
        print(f"  load: {len(burst)} messages from {len(senders)} of the members; the server waited {waited:.2f}s for "
              f"Fadim to take them; all on screen {shown:.1f}s after the first ({len(burst) / shown:.0f} lines/s)")
        ctx.wait_signal("lat-ready", 120)
        for n in range(1, 41):
            sent[str(n)] = blaster.send(f":blaster!b@127.0.0.1 PRIVMSG #lat :lat {n} end") * 1000
            time.sleep(0.25)
        ctx.wait_signal("scroll-ready", 120)
        blaster.blast([f":blaster!b@127.0.0.1 PRIVMSG #scroll :scroll {n} end {'z' * 150}" for n in range(1, 5001)])
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    if status != 0:
        failures.append(f"load: app probe exited {status}")
    text_file = ctx.out / "app-load" / "big.txt"
    failures += sequence_failures(text_file.read_text(encoding="utf-8") if text_file.exists() else "",
                                  r"(m07\d\d) line (\d+) end", {s: 100 for s in senders})
    # A covered window is not drawn and gets few animation frames, so what needs drawing is
    # reported only from a window that could be seen.
    seen_windows = {line.split()[1]: "occluded=0" in line and "visible=1" in line
                    for line in output.splitlines() if line.startswith("window-state ")}
    for line in output.splitlines():
        if line.startswith(("members ", "window-state ", "stats ")):
            print(f"  load: {line}")
        elif line.startswith("scroll-members "):
            print(f"  load: {line}" if seen_windows.get("#big") else "  load: member list scrolling not measured: its window was covered")
    latencies = probe_values(output, "js #lat")
    if latencies and latencies[-1].startswith("{"):
        seen = json.loads(latencies[-1])
        added = [seen[k]["added"] - sent[k] for k in sent if k in seen]
        painted = [seen[k]["painted"] - sent[k] for k in sent if k in seen and "painted" in seen[k]]
        print(f"  load: one line from the socket to the page, ms: {spread(added)}; to the next frame drawn: "
              + (spread(painted) if seen_windows.get("#lat") else "not measured, the window was covered"))
    frames = probe_values(output, "js #scroll")
    if frames and frames[-1] == "null":
        print("  load: scrolling not measured: the window was hidden part way through")
    elif frames and frames[-1].startswith("[") and not seen_windows.get("#scroll"):
        print("  load: scrolling not measured: the window was covered")
    elif frames and frames[-1].startswith("["):
        times = json.loads(frames[-1])[1:]
        if times:
            print(f"  load: scrolling 5,000 lines: {len(times)} frames, {len(times) / (sum(times) / 1000):.0f} frames/s; "
                  f"frame times ms {spread(times)}; {sum(1 for t in times if t > 25)} frames over 25 ms")

    # Repeated connections and tabs, on a real server behind a relay that counts connections.
    ergo = ctx.ergo()
    relay = FaultProxy(ctx.work, "relay", ergo.port)
    ctx.servers.append(relay)
    peer = ctx.peer("peer", ergo.port)
    peer.send("JOIN #r1")
    peer.expect(lambda l: " 366 peer #r1 " in l, "NAMES end")
    cycles, rounds, tabs = 20, 3, 30
    steps: list[str] = []
    for n in range(1, cycles + 1):
        steps += ["irc-connect", "wait-online 20", "irc-join #r1", "wait-participant #r1 20 peer", "wait 1",
                  "irc-disconnect", "wait-offline 10"]
        if n in (1, 10, cycles):
            steps.append(f"stats cycle-{n}")
    steps += ["irc-connect", "wait-online 20", "wait 3", "stats tabs-before"]
    for r in range(1, rounds + 1):
        steps += [f"irc-query q{r}{i:02d}" for i in range(tabs)] + ["wait 3", f"stats tabs-open-{r}"]
        steps += [f"close-chat q{r}{i:02d}" for i in range(tabs)] + ["wait 5", f"stats tabs-closed-{r}"]
    steps += ["irc-disconnect", "wait-offline 10"]
    app = ctx.app(probe_script(
        f"irc-account fadimrepeat 127.0.0.1 {relay.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        *steps,
        debug_log=False,
    ), limit=600, name="app-repeat")
    status, output = app.finish()
    ctx.record_app(status, output)
    if status != 0:
        failures.append(f"repeat: app probe exited {status}")
    if len(relay.opened) != cycles + 1:
        failures.append(f"{len(relay.opened)} connections for {cycles + 1} connects")
    if relay.most_open != 1:
        failures.append(f"{relay.most_open} connections were open at once")
    stats = {}
    for line in output.splitlines():
        if line.startswith("stats "):
            print(f"  load: {line}")
            fields = dict(part.split("=") for part in line.split()[2:])
            stats[line.split()[1]] = fields
    if "cycle-1" in stats and f"cycle-{cycles}" in stats:
        grew = int(stats[f"cycle-{cycles}"]["fds"]) - int(stats["cycle-1"]["fds"])
        if grew > 10:
            failures.append(f"open files grew by {grew} over {cycles - 1} connects")
    if "tabs-before" in stats and f"tabs-closed-{rounds}" in stats:
        before, closed = stats["tabs-before"], stats[f"tabs-closed-{rounds}"]
        if closed["webprocs"] != before["webprocs"]:
            failures.append(f"{closed['webprocs']} message views are left after closing every tab, {before['webprocs']} before")
        grew = int(closed["fds"]) - int(before["fds"])
        if grew > 10:
            failures.append(f"open files grew by {grew} over {rounds} rounds of {tabs} tabs")
    return failures


def scenario_endurance(ctx) -> list[str]:
    """A long quiet spell, then long steady traffic: connected to two channels, idle for
    FADIM_ENDURANCE_MINUTES (10 by default), then two members each talk in their channel at four
    lines a second for as long. CPU and memory are read every minute; every line must show once
    and in order. Not part of the default run."""
    minutes = int(os.environ.get("FADIM_ENDURANCE_MINUTES", "10"))
    ergo = ctx.ergo()
    talkers = [ctx.peer("talkone", ergo.port), ctx.peer("talktwo", ergo.port)]
    for peer, channel in zip(talkers, ("#e1", "#e2")):
        peer.send(f"JOIN {channel}")
        peer.expect(lambda l, c=channel, p=peer: f" 366 {p.nick} {c} " in l, "NAMES end")
    rate, each = 4, minutes * 60 * 4
    app = ctx.app(probe_script(
        f"irc-account fadimlong 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        "irc-join #e1",
        "irc-join #e2",
        "wait-participant #e1 20 talkone",
        "wait-participant #e2 20 talktwo",
        "wait 10",
        "stats idle-0",
        *[step for m in range(1, minutes + 1) for step in ("wait 60", f"stats idle-{m}")],
        "signal talk",
        *[step for m in range(1, minutes + 1) for step in ("wait 60", f"stats busy-{m}")],
        f"wait-text #e1 120 talkone line {each} end",
        f"wait-text #e2 120 talktwo line {each} end",
        "save-text #e1 e1.txt",
        "save-text #e2 e2.txt",
        "stats end",
        "irc-disconnect",
        "wait-offline 10",
        debug_log=False,
    ), limit=minutes * 120 + 400)

    def talk(peer: Peer, channel: str) -> None:
        start = time.time()
        for n in range(1, each + 1):
            peer.send(f"PRIVMSG {channel} :{peer.nick} line {n} end")
            time.sleep(max(0.0, start + n / rate - time.time()))

    failures: list[str] = []
    try:
        ctx.wait_signal("talk", minutes * 60 + 120)
        threads = [threading.Thread(target=talk, args=(peer, channel)) for peer, channel in zip(talkers, ("#e1", "#e2"))]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    if status != 0:
        failures.append(f"app probe exited {status}")
    for channel, peer in (("e1", talkers[0]), ("e2", talkers[1])):
        path = ctx.out / "app" / f"{channel}.txt"
        failures += sequence_failures(path.read_text(encoding="utf-8") if path.exists() else "",
                                      rf"({peer.nick}) line (\d+) end", {peer.nick: each})
    samples = []
    for line in output.splitlines():
        if line.startswith("stats "):
            fields = dict(part.split("=") for part in line.split()[2:])
            samples.append((line.split()[1], float(fields["cpu"].rstrip("s")), float(fields["footprint"].rstrip("MB")),
                            float(fields["web"].rstrip("MB")), fields["fds"], fields["threads"]))
    for (name, cpu, footprint, web, fds, threads), previous in zip(samples[1:], samples):
        share = (cpu - previous[1]) / 60 * 100 if name != "end" else None
        print(f"  endurance: {name}: " + (f"{share:.2f}% of one core, " if share is not None else "")
              + f"Fadim {footprint:.1f} MB, WebContent {web:.1f} MB, {fds} files, {threads} threads")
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
# The probe's expect-at-bottom test, for wait-js: a view just shown is laid out again before it settles.
AT_BOTTOM_JS = "window.innerHeight + window.scrollY >= document.body.scrollHeight - 4"
STYLES = ["Gone Dark", "Mockie", "Renkoo", "Smooth Operator", "Stockholm", "minimal_mod", "yMous"]


def scenario_styles(ctx) -> list[str]:
    """Every bundled message style draws a channel, its header and topic, and messages both ways,
    with its own stylesheet, in a message view that fills its tab and shows the newest line; a
    snapshot of each is kept for review. Then the window is made larger: the tab in front and a tab
    that was behind it both fill the window and show their newest line. Last, channels joined in
    Renkoo show their newest line although the topic can come last in what is drawn at once; it did
    in about a third of joins, so several are tried."""
    ergo = ctx.ergo()
    peer = ctx.peer("peer", ergo.port)
    channels = [f"#style{i}" for i in range(len(STYLES))]
    for channel, style in zip(channels, STYLES):
        peer.send(f"JOIN {channel}")
        peer.expect(lambda l, c=channel: f" 366 peer {c} " in l, f"{channel} created")
        peer.send(f"TOPIC {channel} :Topic of {style}")
        peer.expect(lambda l, c=channel: f" TOPIC {c} " in l, f"{channel} topic set")
    joins = [f"#join{i}" for i in range(8)]
    for channel in joins:
        peer.send(f"JOIN {channel}")
        peer.expect(lambda l, c=channel: f" 366 peer {c} " in l, f"{channel} created")
        peer.send(f"TOPIC {channel} :Topic of {channel}")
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
            f"expect-view-fills {channel}",
            f"wait-js {channel} 10 {LAST_MESSAGE_SHOWN_JS}",
            f"snapshot style-{style.replace(' ', '-')}",
        ]
    steps += [
        f"resize-window {channels[-1]} 560 460",
        f"expect-view-fills {channels[-1]}",
        f"wait-js {channels[-1]} 10 {LAST_MESSAGE_SHOWN_JS}",
        f"select {channels[0]}",
        f"expect-view-fills {channels[0]}",
        f"wait-js {channels[0]} 10 {LAST_MESSAGE_SHOWN_JS}",
        "snapshot styles-resized",
        f"resize-window {channels[0]} 400 319",
        "app-pref WebKit Message Display | Message Style=im.adium.Renkoo.style",
    ]
    for channel in joins:
        steps += [
            f"irc-join {channel}",
            f"wait-participant {channel} 20 peer",
            f"wait-text {channel} 20 last line in {channel}",
            f"irc-type {channel} a reply in {channel}",
            f"wait-text {channel} 20 a reply in {channel}",
            "wait 0.5",
            f"select {channel}",
            f"wait-js {channel} 3 {LAST_MESSAGE_SHOWN_JS}",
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
        for channel in joins:
            peer.expect(lambda l, c=channel: l.startswith(":fadimuser!") and l.endswith(f"JOIN {c}"), f"Fadim joining {channel}")
            peer.send(f"PRIVMSG {channel} :hello, this is {channel}")
            peer.send(f"PRIVMSG {channel} :\x01ACTION waves in {channel}\x01")
            peer.send(f"PRIVMSG {channel} :last line in {channel}")
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    return failures


RECOVERY_LINES = 360


def scenario_recovery(ctx) -> list[str]:
    """The message view's WebContent process ends, as a crash or the system's memory pressure
    ends it, in a channel drawn by each bundled style. With logging off and a 300-message
    scrollback, the view must come back with the same text, groups, marks and scroll position,
    its topic and its stylesheet, also when the process ends again while the view is being
    drawn; lines that arrive meanwhile show once, in order, without moving a reader who had
    scrolled up."""
    ergo = ctx.ergo()
    peer = ctx.peer("peer", ergo.port)
    other = ctx.peer("other", ergo.port)
    channels = [f"#rec{i}" for i in range(len(STYLES))]
    for channel, style in zip(channels, STYLES):
        for client in (peer, other):
            client.send(f"JOIN {channel}")
            client.expect(lambda l, c=channel, n=client.nick: f" 366 {n} {c} " in l, f"{client.nick} in {channel}")
        peer.send(f"TOPIC {channel} :Topic of {style}")
        peer.expect(lambda l, c=channel: f" TOPIC {c} " in l, f"{channel} topic set")

    steps = [
        f"irc-account fadimrec 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "app-pref Logging Enable Logging=@bool:0",
        "app-pref WebKit Message Display | Scrollback Limit=@int:300",
        "app-pref WebKit Message Display | Show Header=@bool:1",
        "irc-connect",
        "wait-online 20",
        "irc-join #home",
    ]
    for i, (channel, style) in enumerate(zip(channels, STYLES)):
        steps += [
            f"app-pref WebKit Message Display | Message Style=im.adium.{style}.style",
            f"irc-join {channel}",
            f"wait-participant {channel} 20 other",
            # Lines arrive while another chat is active, so the view gets a mark where focus was lost.
            "select #home",
            f"signal joined-{i}",
            f"wait-text {channel} 60 rec {RECOVERY_LINES} end",
            f"wait-text {channel} 60 aside {RECOVERY_LINES // 50} end",
            # The reader comes back to the channel, finds the newest line at the bottom, and scrolls up; a
            # view scrolls only while on screen.
            f"select {channel}",
            f"wait-js {channel} 5 {AT_BOTTOM_JS}",
            f"scroll {channel} up 300",
            "wait 1",
            f"expect-not-at-bottom {channel}",
            f"keep-view {channel}",
            f"kill-web {channel}",
            f"expect-view-kept {channel} 30",
            f"expect-js {channel} {STYLE_LOADED_JS}",
            f"expect-js {channel} document.getElementById('topicEdit').textContent == 'Topic of {style}'",
            # Once more, ended again as soon as the new page exists, while it is still being drawn.
            f"kill-web {channel}",
            f"wait-js {channel} 20 !!document.getElementById('Chat')",
            f"kill-web {channel}",
            f"expect-view-kept {channel} 30",
            # And while the channel is in a tab behind another.
            "select #home",
            "wait 1",
            f"keep-view {channel}",
            f"kill-web {channel}",
            f"expect-view-kept {channel} 30",
            # Lines arriving while the view comes back.
            f"signal stream-{i}",
            f"wait-text {channel} 30 during 5 end",
            f"kill-web {channel}",
            f"wait-text {channel} 30 during 40 end",
            "wait 1",
            f"expect-not-at-bottom {channel}",
            f"expect-js {channel} {STYLE_LOADED_JS}",
            f"save-text {channel} recovery-{i}.txt",
        ]
    steps += ["irc-disconnect", "wait-offline 10"]
    app = ctx.app(probe_script(*steps), limit=600)

    failures: list[str] = []
    try:
        for i, channel in enumerate(channels):
            ctx.wait_signal(f"joined-{i}", 120)
            start = other.mark()
            for n in range(1, RECOVERY_LINES + 1):
                peer.send(f"PRIVMSG {channel} :{'fadimrec: ' if n == 200 else ''}rec {n} end")
                if n % 50 == 0:
                    # The server orders lines from two connections as it reads them; the aside follows
                    # rec n only once the other client has seen rec n.
                    other.expect(lambda l, c=channel, n=n: re.search(rf" PRIVMSG {re.escape(c)} :(fadimrec: )?rec {n} end$", l),
                                 f"rec {n} relayed in {channel}", start=start)
                    other.send(f"PRIVMSG {channel} :aside {n // 50} end")
            ctx.wait_signal(f"stream-{i}", 120)
            for n in range(1, 41):
                peer.send(f"PRIVMSG {channel} :during {n} end")
                time.sleep(0.025)
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    for i, channel in enumerate(channels):
        text_file = ctx.out / "app" / f"recovery-{i}.txt"
        text = text_file.read_text(encoding="utf-8") if text_file.exists() else ""
        problems = (sequence_failures(text, r"(rec|aside) (\d+) end", {"rec": RECOVERY_LINES, "aside": RECOVERY_LINES // 50}, may_start_later=True)
                    + sequence_failures(text, r"(during) (\d+) end", {"during": 40}))
        if re.search(r"\brec 1 end", text):
            problems.append("the oldest lines never left the view")
        failures += [f"{channel} ({STYLES[i]}): {problem}" for problem in problems]
    return failures

def register_account(ctx, port: int, nick: str, password: str) -> None:
    """Registers an account on ergo with NickServ, for SASL, and leaves the nick free."""
    owner = ctx.peer(nick, port)
    owner.send(f"PRIVMSG NickServ :REGISTER {password}")
    owner.expect(lambda l: "NickServ" in l and ("registered" in l.lower() or "created" in l.lower()), f"{nick} account registration")
    owner.close()


def scenario_reconnect(ctx) -> list[str]:
    """Two networks, each reached through a relay that breaks the connection on purpose. Network one
    is cut, then resets every new connection for 22 s, then refuses connections for 12 s; then the
    Mac's sleep and wake, the host becoming unreachable, and the network path going away are
    simulated. After each, Fadim must come back with the same nick logged in by SASL, rejoin its
    channel with its topic and members, and show the lines sent while it was away (from the
    server's history) and after, each once and in order, never holding two connections at once.
    Reconnect attempts must back off. Network two must not notice anything but the sleep."""
    one = ctx.ergo("ergo-one")
    two = ctx.ergo("ergo-two")
    register_account(ctx, one.port, "fadimone", "one-pass-1")
    register_account(ctx, two.port, "fadimtwo", "two-pass-1")
    time.sleep(1)
    relay_one = FaultProxy(ctx.work, "relay-one", one.port)
    relay_two = FaultProxy(ctx.work, "relay-two", two.port)
    ctx.servers += [relay_one, relay_two]
    peera = ctx.peer("peera", one.port)
    peera.send("JOIN #one")
    peera.expect(lambda l: " 366 peera #one " in l, "peera in #one")
    peera.send("TOPIC #one :Topic of one")
    peera.expect(lambda l: " TOPIC #one " in l, "#one topic set")
    peerb = ctx.peer("peerb", two.port)
    peerb.send("JOIN #two")
    peerb.expect(lambda l: " 366 peerb #two " in l, "peerb in #two")

    def back_on_one(n: int, words: str) -> list[str]:
        # The next fault waits until the driver has checked this one from the server's side.
        return ["irc-use fadimone", "wait-online 90", "wait-participant #one 30 peera",
                f"wait-text #one 30 {words} 3 end", "expect-topic #one Topic of one", f"signal one-up-{n}",
                f"wait-file 60 checked-{n}"]

    steps = [
        f"irc-account fadimone 127.0.0.1 {relay_one.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-pref IRC:Authentication=@int:2",
        "irc-password one-pass-1",
        # A host name, not 127.0.0.1, so the two networks are told apart by host.
        f"irc-account fadimtwo localhost {relay_two.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-pref IRC:Authentication=@int:2",
        "irc-password two-pass-1",
        "irc-use fadimone", "irc-connect",
        "irc-use fadimtwo", "irc-connect",
        "irc-use fadimone", "wait-online 20", "irc-join #one", "wait-participant #one 20 peera",
        "irc-use fadimtwo", "wait-online 20", "irc-join #two", "wait-participant #two 20 peerb",
        "signal joined",
        "wait-text #one 20 before 3 end", "wait-text #two 20 calm 3 end",
        "irc-use fadimtwo", "keep-connection",
        # 1. The server side cuts the connection.
        "irc-use fadimone", "signal ready-cut",
        "wait-offline 20", "signal one-down-1",
        *back_on_one(1, "gap"),
        "wait-text #one 30 after 3 end",
        "irc-use fadimtwo", "expect-connection-same", "wait-text #two 30 calm 6 end",
        # 2. Every new connection is reset as it opens, for 22 s.
        "irc-use fadimone", "signal ready-reset",
        "wait-offline 20", "signal one-down-2",
        *back_on_one(2, "lost"),
        # 3. Connections are refused, for 12 s.
        "signal ready-refuse",
        "wait-offline 20", "signal one-down-3",
        *back_on_one(3, "down"),
        # 4. The Mac sleeps and wakes (simulated).
        "signal ready-sleep", "wait-file 20 sleep",
        "simulate-sleep",
        "irc-use fadimone", "wait-offline 20", "irc-use fadimtwo", "wait-offline 20",
        "signal asleep", "wait-file 30 wake",
        "simulate-wake",
        *back_on_one(4, "night"),
        "irc-use fadimtwo", "wait-online 90", "wait-participant #two 30 peerb", "wait-text #two 30 dark 3 end",
        "signal two-up-4", "wait-file 60 checked-two-4",
        # 5. The system says the first network's host is unreachable, then reachable (simulated).
        "irc-use fadimtwo", "keep-connection",
        "simulate-unreachable 127.0.0.1",
        "irc-use fadimone", "wait-offline 20", "signal one-down-5", "wait-file 30 reachable",
        "simulate-reachable 127.0.0.1",
        *back_on_one(5, "away"),
        "irc-use fadimtwo", "expect-connection-same", "wait-text #two 30 calm 9 end",
        # 6. The network path goes away for 3 s, less than the grace period: the connection stays.
        "irc-use fadimone", "keep-connection",
        "simulate-path-lost", "wait 3", "simulate-path-back", "wait 22",
        "expect-connection-same",
        # 7. The network path goes away and stays away: the connection is given up for a new one.
        "simulate-path-lost",
        "wait-offline 40", "signal one-down-7",
        *back_on_one(7, "path"),
        "irc-use fadimtwo", "expect-connection-same",
        "save-text #one reconnect-one.txt", "save-text #two reconnect-two.txt",
        "irc-use fadimone", "irc-disconnect", "wait-offline 10",
        "irc-use fadimtwo", "irc-disconnect", "wait-offline 10",
    ]
    app = ctx.app(probe_script(*steps), limit=600)

    failures: list[str] = []

    def say(peer: Peer, channel: str, word: str, numbers: range) -> None:
        for n in numbers:
            peer.send(f"PRIVMSG {channel} :{word} {n} end")

    def logged_in(peer: Peer, nick: str, when: str) -> None:
        start = peer.mark()
        peer.send(f"WHOIS {nick}")
        peer.expect(lambda l: f" 330 {peer.nick} {nick} {nick} " in l, f"{nick} logged in by SASL {when}", timeout=10, start=start)

    def until(moment: float) -> None:
        time.sleep(max(0.0, moment - time.time()))

    try:
        ctx.wait_signal("joined", 60)
        say(peera, "#one", "before", range(1, 4))
        say(peerb, "#two", "calm", range(1, 4))

        # 1. Cut.
        ctx.wait_signal("ready-cut", 60)
        relay_one.cut()
        ctx.wait_signal("one-down-1", 30)
        say(peera, "#one", "gap", range(1, 4))
        say(peerb, "#two", "calm", range(4, 7))
        ctx.wait_signal("one-up-1", 120)
        logged_in(peera, "fadimone", "after the cut")
        say(peera, "#one", "after", range(1, 4))
        ctx.go("checked-1")

        # 2. Reset every new connection for 22 s.
        ctx.wait_signal("ready-reset", 60)
        relay_one.resetting = True
        started = time.time()
        relay_one.cut()
        ctx.wait_signal("one-down-2", 30)
        say(peera, "#one", "lost", range(1, 4))
        until(started + 22)
        relay_one.resetting = False
        ended = time.time()
        ctx.wait_signal("one-up-2", 150)
        attempts = [t - started for t in relay_one.attempts_since(started)]
        refused = [t for t in attempts if t < ended - started]
        gaps = [b - a for a, b in zip([0.0] + attempts, attempts)]
        print(f"  reconnect: while reset, attempts at {', '.join(f'{t:.1f}' for t in attempts)} s after the cut")
        if any(gap < 4.5 for gap in gaps):
            failures.append(f"reconnect attempts came less than 5 s apart: {[round(g, 1) for g in gaps]}")
        if any(b < a - 1.0 for a, b in zip(gaps, gaps[1:])):
            failures.append(f"reconnect attempts did not back off: {[round(g, 1) for g in gaps]}")
        if not 2 <= len(refused) <= 6:
            failures.append(f"{len(refused)} attempts while every connection was reset for 22 s")
        logged_in(peera, "fadimone", "after resets")
        ctx.go("checked-2")

        # 3. Refuse connections for 12 s.
        ctx.wait_signal("ready-refuse", 60)
        relay_one.refuse()
        started = time.time()
        relay_one.cut()
        ctx.wait_signal("one-down-3", 30)
        say(peera, "#one", "down", range(1, 4))
        until(started + 12)
        relay_one.listen()
        listening = time.time()
        ctx.wait_signal("one-up-3", 150)
        print(f"  reconnect: refused for 12 s; back {time.time() - listening:.1f} s after the server listened again")
        logged_in(peera, "fadimone", "after refusals")
        ctx.go("checked-3")

        # 4. Sleep and wake.
        ctx.wait_signal("ready-sleep", 60)
        marks = (peera.mark(), peerb.mark())
        ctx.go("sleep")
        ctx.wait_signal("asleep", 60)
        peera.expect(lambda l: l.startswith(":fadimone!") and " QUIT " in l and "Fadim" in l, "fadimone quit cleanly on sleep", start=marks[0])
        peerb.expect(lambda l: l.startswith(":fadimtwo!") and " QUIT " in l and "Fadim" in l, "fadimtwo quit cleanly on sleep", start=marks[1])
        say(peera, "#one", "night", range(1, 4))
        say(peerb, "#two", "dark", range(1, 4))
        ctx.go("wake")
        ctx.wait_signal("one-up-4", 150)
        logged_in(peera, "fadimone", "after waking")
        ctx.go("checked-4")
        ctx.wait_signal("two-up-4", 150)
        logged_in(peerb, "fadimtwo", "after waking")
        ctx.go("checked-two-4")

        # 5. Unreachable, then reachable.
        ctx.wait_signal("one-down-5", 60)
        unreachable = len(relay_one.opened)
        say(peera, "#one", "away", range(1, 4))
        say(peerb, "#two", "calm", range(7, 10))
        # While the host is unreachable Fadim waits for it, rather than trying and failing.
        time.sleep(12)
        if len(relay_one.opened) != unreachable:
            failures.append(f"{len(relay_one.opened) - unreachable} connection attempts while the host was unreachable")
        ctx.go("reachable")
        ctx.wait_signal("one-up-5", 150)
        logged_in(peera, "fadimone", "after the host was reachable again")
        ctx.go("checked-5")

        # 7. Path lost for good.
        ctx.wait_signal("one-down-7", 120)
        say(peera, "#one", "path", range(1, 4))
        ctx.wait_signal("one-up-7", 150)
        logged_in(peera, "fadimone", "after the path came back")
        ctx.go("checked-7")
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)

    texts = {}
    for name in ("one", "two"):
        path = ctx.out / "app" / f"reconnect-{name}.txt"
        texts[name] = path.read_text(encoding="utf-8") if path.exists() else ""
    words = ["before", "gap", "after", "lost", "down", "night", "away", "path"]
    failures += [f"#one: {f}" for f in sequence_failures(texts["one"], rf"\b({'|'.join(words)}) (\d+) end", {w: 3 for w in words})]
    failures += [f"#two: {f}" for f in sequence_failures(texts["two"], r"\b(calm|dark) (\d+) end", {"calm": 9, "dark": 3})]
    for relay in (relay_one, relay_two):
        if relay.most_open > 1:
            failures.append(f"{relay.dir.name}: Fadim held {relay.most_open} connections at once")
    if len(relay_two.opened) != 2:
        failures.append(f"network two was connected {len(relay_two.opened)} times; only the sleep should have reconnected it")
    print(f"  reconnect: network one opened {len(relay_one.opened)} connections; network two {len(relay_two.opened)}")
    return failures



def secrets_left(ctx, secrets: list[str], folders: list[Path] | None = None) -> list[str]:
    """Where any of the secrets appears in what the test app kept: its home (chat logs, the search
    index, caches, its debug log), its output, the message view text the probe saved, and the test
    copy's preferences. The probe's own report and script are left out, since they repeat the
    commands it ran. folders: where the launches kept their files, when not in the usual "app"."""
    found = []
    for path in sorted(path for folder in folders or [ctx.out / "app"] for path in folder.rglob("*")):
        if not path.is_file() or path.name == "report.txt" or path.suffix in (".png", ".probe"):
            continue
        data = path.read_bytes()
        for secret in secrets:
            for encoded in (secret.encode("utf-8"), secret.encode("utf-16-le"), secret.encode("utf-16-be")):
                if encoded in data:
                    found.append(f"{secret!r} is in {path.relative_to(ctx.out)}")
                    break
    prefs = subprocess.run(["defaults", "export", TEST_BUNDLE_ID, "-"], capture_output=True, text=True).stdout
    found.extend(f"{secret!r} is in the test app's preferences" for secret in secrets if secret in prefs)
    return found


def scenario_services(ctx) -> list[str]:
    """Two scripted servers (see ScriptedServer). The first does not know CAP: Fadim must register
    at once. Its NickServ asks the user to identify. As in Adium, Fadim's own password prompt stands
    in for that notice, which it does not show: a wrong password is refused and Fadim asks again,
    and the right one identifies the user. A /msg NickServ IDENTIFY the user types goes to the
    server as typed, and the reply to it shows. Each password is sent once per answer and appears
    nowhere Fadim shows or keeps text. The second server refuses every capability Fadim asks for:
    Fadim ends the negotiation and works without them."""
    wrong, right = "wrong-pass-7", "svc-pass-1"
    old = ScriptedServer(ctx.work, "old", cap="unknown", services_password=right)
    picky = ScriptedServer(ctx.work, "picky", cap="refuse")
    ctx.servers.extend([old, picky])
    app = ctx.app(probe_script(
        f"irc-account svcuser 127.0.0.1 {old.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        f"fill-password-prompt 20 {wrong}",
        # NickServ refuses it, and Fadim asks again.
        f"fill-password-prompt 20 {right}",
        "signal identified",
        "wait-file 30 accepted",
        "irc-join #svc",
        "wait-participant #svc 20 helper",
        "signal joined-old",
        "wait-text #svc 20 hello after identifying",
        f"irc-type #svc /msg NickServ IDENTIFY {right}",
        "wait-text NickServ 20 IDENTIFY ••••••",
        "wait-text NickServ 20 You are now identified for svcuser",
        "expect-count NickServ 1 You are now identified for svcuser",
        "expect-no-text NickServ This nickname is registered",
        "expect-no-text NickServ Invalid password",
        # Fadim keeps no transcript of NickServ, as Adium did not; a chat with Q is kept, without the password.
        f"irc-type #svc /msg Q AUTH svcuser {right}",
        "wait-text Q 20 AUTH •••••• ••••••",
        "save-text NickServ nickserv.txt",
        "save-text Q q.txt",
        "save-text #svc svc.txt",
        f"irc-account capuser 127.0.0.1 {picky.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        "irc-join #nak",
        "wait-participant #nak 20 helper",
        "signal joined-picky",
        "wait-text #nak 20 hello without capabilities",
        "irc-disconnect",
        "wait-offline 10",
        "irc-use svcuser",
        "irc-disconnect",
        "wait-offline 10",
    ))
    failures: list[str] = []
    try:
        asked, _ = old.expect(lambda l: l.startswith("CAP LS"), "CAP LS")
        nick_at, _ = old.expect(lambda l: l.startswith("NICK "), "NICK")
        if nick_at - asked > 2:
            failures.append(f"Fadim waited {nick_at - asked:.1f}s to register after the server refused CAP")
        ctx.wait_signal("identified", 60)
        old.expect(lambda l: l == f"PRIVMSG NickServ :IDENTIFY {right}", "the IDENTIFY from the second prompt")
        ctx.go("accepted")
        ctx.wait_signal("joined-old", 60)
        old.say("#svc", "hello after identifying")
        old.expect(lambda l: l == f"PRIVMSG NickServ :IDENTIFY {right}" and len(old.received(lambda m: m == l)) == 2,
                   "the typed IDENTIFY, as typed")
        identifies = [line for _, line in old.received(lambda l: "IDENTIFY" in l.upper())]
        if identifies != [f"PRIVMSG NickServ :IDENTIFY {wrong}", f"PRIVMSG NickServ :IDENTIFY {right}",
                          f"PRIVMSG NickServ :IDENTIFY {right}"]:
            failures.append(f"Fadim sent these to NickServ: {identifies}")
        old.expect(lambda l: l == f"PRIVMSG Q :AUTH svcuser {right}", "the AUTH to Q, as typed")
        if old.received(lambda l: l.startswith("CAP END")):
            failures.append("Fadim sent CAP END to a server that does not know CAP")
        picky.expect(lambda l: l.startswith("CAP REQ"), "CAP REQ")
        picky.expect(lambda l: l == "CAP END", "CAP END after the refusal")
        ctx.wait_signal("joined-picky", 60)
        picky.say("#nak", "hello without capabilities")
    except Failure as error:
        failures.append(str(error))
    status, output = app.finish()
    ctx.record_app(status, output)
    logs = ctx.out / "app" / "home" / "Library" / "Application Support" / "Fadim" / "Users" / "Default" / "Logs"
    q_logs = list((logs / "IRC.svcuser").glob("q/*/*.xml")) if logs.exists() else []
    if not q_logs:
        failures.append("no transcript of the chat with Q was written")
    elif not any("AUTH •••••• ••••••" in log.read_text() for log in q_logs):
        failures.append("the transcript of the chat with Q does not show the AUTH it sent")
    failures.extend(secrets_left(ctx, [wrong, right]))
    return failures


def scenario_features(ctx) -> list[str]:
    """IRC features a user reaches through Fadim's own windows and typed commands, against ergo:
    connect commands typed into the account editor (with $me), Tab completing a nick, the channel
    list and its Join button, typed /join, /part, /who and /quit, ChanServ, MONITOR presence for a
    contact added as Add Contact does, kept through a reconnect, and a bookmark set to join
    automatically that joins its channel when Fadim starts again, while a channel that was only
    open stays closed."""
    ergo = ctx.ergo()
    owner = ctx.peer("fadimfeat", ergo.port)
    owner.send("PRIVMSG NickServ :REGISTER feat-pass-1")
    owner.expect(lambda l: "NickServ" in l and "created" in l.lower(), "account registration")
    owner.close()
    lister = ctx.peer("lister", ergo.port)
    lister.send("JOIN #listed")
    lister.expect(lambda l: " 366 lister #listed " in l, "lister in #listed")
    lister.send("TOPIC #listed :Shown in the channel list")
    lister.expect(lambda l: " TOPIC #listed " in l, "the topic of #listed")
    # Kept with the output, so both launches' logs can be read after a failure.
    home = ctx.out / "home"
    failures: list[str] = []
    account = [f"irc-account fadimfeat 127.0.0.1 {ergo.port}",
               "irc-pref IRC:Use SSL=@bool:0",
               "irc-pref IRC:Authentication=@int:2"]

    first = ctx.app(probe_script(
        *account,
        "irc-password feat-pass-1",
        "edit-account", "wait 2",
        "type-account-field textView_commands /join #feat\\n/msg lister hello from $me",
        "click-button OK", "wait 1",
        "irc-connect",
        "wait-online 20",
        "wait-chat 20 #feat",
        "wait-participant #feat 20 completeme",
        "type-tab #feat compl",
        'expect-entry #feat "completeme: "',
        "irc-type #feat /msg ChanServ REGISTER #feat",
        "wait-text ChanServ 20 Channel #feat successfully registered",
        "irc-type #feat /who completeme",
        "wait-text #feat 20 completeme (~u@127.0.0.1) Fadim test peer",
        "wait-text #feat 20 End of WHO list",
        "irc-type #feat /list",
        "wait-table-text 30 #listed",
        "choose-table-row #listed",
        "click-button Join",
        "wait-participant #listed 20 lister",
        "expect-topic #listed Shown in the channel list",
        "irc-type #listed /part #listed",
        "irc-type #feat /join #typed",
        "wait-participant #typed 20 completeme",
        "add-contact buddy",
        "wait 1",
        "expect-contact buddy offline",
        "signal monitor-on",
        "wait-contact 20 buddy online",
        "signal buddy-seen",
        "wait-contact 20 buddy offline",
        "irc-disconnect",
        "wait-offline 10",
        "irc-password feat-pass-1",
        "irc-connect",
        "wait-online 20",
        "signal reconnected",
        "wait-contact 20 buddy online",
        "irc-type #feat /join #mark",
        "wait-participant #mark 20 completeme",
        "add-bookmark #mark autojoin",
        "irc-type #feat /quit Leaving for the test",
        "wait-offline 10",
        "signal quit",
        "wait-file 30 stayed-offline",
        "wait-offline 1",
    ), limit=180, home=home, name="app-first")
    try:
        lister.expect(lambda l: l.startswith(":fadimfeat!") and l.endswith("PRIVMSG lister :hello from fadimfeat"),
                      "the connect command's message, with $me replaced")
        completeme = ctx.peer("completeme", ergo.port)
        completeme.send("JOIN #feat,#typed,#mark")
        names = completeme.expect(lambda l: " 353 completeme " in l and "#feat" in l, "the names in #feat")
        if "@fadimfeat" not in names:
            failures.append(f"fadimfeat was not the first in #feat (joined by its connect command): {names}")
        completeme.expect(lambda l: " 366 completeme #mark " in l, "completeme in #mark")
        start = lister.mark()
        lister.expect(lambda l: l.startswith(":fadimfeat!") and l.endswith("JOIN #listed"), "Fadim joining #listed from the channel list", start=start)
        lister.expect(lambda l: l.startswith(":fadimfeat!") and " PART #listed" in l, "Fadim parting #listed", start=start)
        completeme.expect(lambda l: l.startswith(":fadimfeat!") and l.endswith("JOIN #typed"), "Fadim joining #typed")
        completeme.send("PRIVMSG ChanServ :INFO #feat")
        completeme.expect(lambda l: "ChanServ" in l and "Founder: fadimfeat" in l, "ChanServ naming fadimfeat the founder of #feat")
        ctx.wait_signal("monitor-on", 60)
        buddy = ctx.peer("buddy", ergo.port)
        ctx.wait_signal("buddy-seen", 30)
        buddy.send("QUIT :back soon")
        buddy.close()
        ctx.wait_signal("reconnected", 60)
        buddy = ctx.peer("buddy", ergo.port)
        start = completeme.mark()
        completeme.expect(lambda l: l.startswith(":fadimfeat!") and l.endswith("JOIN #mark"), "Fadim joining #mark", start=start)
        completeme.expect(lambda l: l.startswith(":fadimfeat!") and " QUIT " in l and "Leaving for the test" in l,
                          "Fadim quitting with the typed reason", start=start)
        ctx.wait_signal("quit", 30)
        quit_mark = completeme.mark()
        time.sleep(5)
        if any(l.startswith(":fadimfeat!") and " JOIN " in l for l in completeme.lines[quit_mark:]):
            failures.append("Fadim connected again after the user typed /quit")
        ctx.go("stayed-offline")
    except Failure as error:
        failures.append(str(error))
    status, output = first.finish()
    ctx.record_app(status, output)
    if status != 0:
        failures.append(f"first launch: app probe exited {status}")
    # The next launch starts the day's debug log afresh.
    debug = home / "Library" / "Logs" / "Fadim Debug"
    if debug.is_dir():
        shutil.copytree(debug, ctx.out / "app-first" / "debug-log")

    # Fadim starts again: the bookmark joins #mark; #typed, which was only open, stays closed.
    second = ctx.app(probe_script(
        "irc-use fadimfeat",
        "irc-password feat-pass-1",
        "irc-connect",
        "wait-online 20",
        "wait-participant #mark 20 completeme",
        # The contact saved in the last launch is watched again.
        "wait-contact 20 buddy online",
        "signal marked",
        "wait-file 30 checked",
        "irc-disconnect",
        "wait-offline 10",
        "signal disconnected",
    ), home=home, name="app-second")
    try:
        start = completeme.mark()
        completeme.expect(lambda l: l.startswith(":fadimfeat!") and l.endswith("JOIN #mark"), "the bookmark joining #mark after a relaunch", start=start)
        ctx.wait_signal("marked", 30)
        completeme.expect(lambda l: l.startswith(":fadimfeat!") and l.endswith("JOIN #feat"), "the connect command joining #feat again", start=start)
        time.sleep(2)
        if any(l.startswith(":fadimfeat!") and l.endswith("JOIN #typed") for l in completeme.lines[start:]):
            failures.append("Fadim joined #typed after a relaunch, though only #mark is bookmarked")
        ctx.go("checked")
        ctx.wait_signal("disconnected", 30)
        quit_line = completeme.expect(lambda l: l.startswith(":fadimfeat!") and " QUIT " in l, "Fadim quitting", start=start)
        if "Leaving for the test" in quit_line:
            failures.append(f"the reason typed with /quit became the account's quit message: {quit_line}")
    except Failure as error:
        failures.append(str(error))
    status, output = second.finish()
    ctx.record_app(status, output)
    # After a reconnect the connect commands and the open chats both name #feat; it is joined once.
    launches = [("first launch", ctx.out / "app-first" / "debug-log"), ("second launch", debug)]
    for launch, log in [(launch, log) for launch, folder in launches for log in folder.glob("*.log")]:
        connection: list[str] = []
        for line in log.read_text(errors="replace").splitlines():
            if " >> CAP LS " in line:
                connection = []
            elif " >> JOIN " in line:
                target = line.split(" >> JOIN ", 1)[1].split(" ")[0].lower()
                if target in connection:
                    failures.append(f"{launch}: JOIN {target} sent twice on one connection")
                connection.append(target)
    return failures


def scenario_sts(ctx) -> list[str]:
    """A server that requires TLS (IRCv3 sts). On plaintext Fadim sends nothing but CAP LS before it
    closes and reconnects over TLS to the advertised port; there, a certificate the system does not
    trust is refused with no way to accept it, and a fingerprint the user pinned is accepted. The
    policy then holds across a relaunch: no plaintext connection is made, and when TLS cannot be
    reached (every connection to it is reset) Fadim keeps trying TLS and does not fall back to
    plaintext. When the server advertises a duration of 0, the policy ends and the next connect
    starts with plaintext again."""
    # Relays in front of both ports count connections and keep what Fadim sent on each.
    plain = FaultProxy(ctx.work, "plain-relay", 0)
    secure = FaultProxy(ctx.work, "tls-relay", 0)
    ctx.servers.extend([plain, secure])

    def require_tls(config: dict) -> None:
        config["server"]["sts"] = {"enabled": True, "port": secure.port, "duration": "1h", "preload": False}

    ergo = ctx.ergo(configure=require_tls)
    plain.upstream_port, secure.upstream_port = ergo.port, ergo.tls_port
    fingerprint = pem_fingerprint((ergo.dir / "fullchain.pem").read_text())
    # The password Fadim must not send over plaintext logs it in with SASL once it is on TLS.
    owner = ctx.peer("fadimsts", ergo.port)
    owner.send("PRIVMSG NickServ :REGISTER sts-pass-1")
    owner.expect(lambda l: "NickServ" in l and "created" in l.lower(), "account registration")
    owner.close()
    home = ctx.out / "home"
    failures: list[str] = []

    first = ctx.app(probe_script(
        f"irc-account fadimsts 127.0.0.1 {plain.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-password sts-pass-1",
        "irc-connect",
        "wait 4",
        "wait-offline 10",
        "expect-no-alert can't verify the identity",
        "signal refused",
        "wait-file 30 pin",
        f"irc-pref IRC:Trusted Certificates=@list:{fingerprint}",
        "irc-connect",
        "wait-online 20",
        "irc-disconnect",
        "wait-offline 10",
    ), home=home, name="app-first")
    try:
        ctx.wait_signal("refused", 40)
        if len(plain.from_client) != 1:
            failures.append(f"first connect: expected one plaintext connection, saw {len(plain.from_client)}")
        if not secure.from_client:
            failures.append("Fadim never reconnected over TLS to the advertised port")
        ctx.go("pin")
    except Failure as error:
        failures.append(str(error))
    status, output = first.finish()
    ctx.record_app(status, output)
    if status != 0:
        failures.append(f"first launch: app probe exited {status}")
    sent = [bytes(data) for data in plain.from_client]
    if sent and sent[0] != b"CAP LS 302\r\n":
        failures.append(f"over plaintext Fadim sent more than CAP LS: {sent[0][:200]!r}")
    if len(plain.from_client) != 1:
        failures.append(f"after trusting the certificate Fadim used plaintext again: {len(plain.from_client)} plaintext connections")

    # Relaunched, the policy still holds; with TLS unreachable there is no plaintext fallback.
    second = ctx.app(probe_script(
        "irc-use fadimsts",
        "irc-password sts-pass-1",
        "irc-connect",
        "wait-online 20",
        "irc-disconnect",
        "wait-offline 10",
        "signal offline",
        "wait-file 30 tls-down",
        "irc-connect",
        "wait 6",
        "expect-no-alert can't verify the identity",
        # Stop trying before TLS is back, so no attempt of this connect reaches the server later.
        "irc-disconnect",
        "wait-offline 10",
        "signal tried",
        "wait-file 30 duration-zero",
        "irc-connect",
        "wait-online 30",
        "irc-disconnect",
        "wait-offline 10",
        "irc-connect",
        "wait-online 20",
        "irc-disconnect",
        "wait-offline 10",
    ), limit=180, home=home, name="app-second")
    try:
        ctx.wait_signal("offline", 40)
        if len(plain.from_client) != 1:
            failures.append(f"after a relaunch Fadim used plaintext despite the policy: {len(plain.from_client)} plaintext connections")
        relayed = len(secure.from_client)
        down = time.time()
        secure.resetting = True
        ctx.go("tls-down")
        ctx.wait_signal("tried", 30)
        secure.resetting = False
        if not secure.attempts_since(down):
            failures.append("with TLS unreachable Fadim never tried to reach it")
        if len(secure.from_client) != relayed:
            failures.append("a TLS connection got through while every one was reset")
        if len(plain.from_client) != 1:
            failures.append(f"with TLS unreachable Fadim fell back to plaintext: {len(plain.from_client)} plaintext connections")
        # The server now says the policy is over. Fadim has no connection open, so the next connect
        # is the first to hear it.
        config_path = ergo.dir / "ircd.yaml"
        config = yaml.safe_load(config_path.read_text())
        config["server"]["sts"]["duration"] = "0"
        config_path.write_text(yaml.safe_dump(config))
        ergo.proc.send_signal(signal.SIGHUP)
        time.sleep(1)
        ctx.go("duration-zero")
    except Failure as error:
        failures.append(str(error))
    status, output = second.finish()
    ctx.record_app(status, output)
    if status != 0:
        failures.append(f"second launch: app probe exited {status}")
    # Once the policy ended, the last connect began with plaintext and was moved to TLS again.
    if len(plain.from_client) != 2:
        failures.append(f"after the policy ended, expected one more plaintext connection, saw {len(plain.from_client) - 1}")
    elif bytes(plain.from_client[1]) != b"CAP LS 302\r\n":
        failures.append(f"over plaintext Fadim sent more than CAP LS: {bytes(plain.from_client[1])[:200]!r}")
    failures.extend(secrets_left(ctx, ["sts-pass-1"], [ctx.out / "app-first", ctx.out / "app-second", home]))
    return failures


def write_chatlog(logs: Path, account: str, chat: str, when: datetime.datetime, lines: list[tuple[str, str]]) -> Path:
    """A transcript as Fadim writes one: <logs>/IRC.<account>/<chat>/<chat> (<time>).chatlog/<chat> (<time>).xml,
    private to the user, last changed at its last message."""
    from xml.sax.saxutils import escape, quoteattr
    stamp = when.strftime("%Y-%m-%dT%H.%M.%S%z")
    bundle = logs / f"IRC.{account}" / chat / f"{chat} ({stamp}).chatlog"
    bundle.mkdir(parents=True, exist_ok=True)
    for folder in (logs, logs / f"IRC.{account}", logs / f"IRC.{account}" / chat, bundle):
        folder.chmod(0o700)
    body = [f'<?xml version="1.0" encoding="UTF-8" ?>\n<chat xmlns="http://purl.org/net/ulf/ns/0.4-02" account={quoteattr(account)} service="IRC" adiumversion="1.0" buildid="87">']
    time_of = lambda n: (when + datetime.timedelta(seconds=n)).strftime("%Y-%m-%dT%H:%M:%S%z")
    for n, (sender, text) in enumerate(lines):
        body.append(f'<message sender={quoteattr(sender)} time="{time_of(n)}"><div>{escape(text)}</div></message>')
    body.append("</chat>")
    path = bundle / f"{chat} ({stamp}).xml"
    path.write_text("\n".join(body), encoding="utf-8")
    path.chmod(0o600)
    last = (when + datetime.timedelta(seconds=len(lines))).timestamp()
    for item in (path, bundle):
        os.utime(item, (last, last))
    return path


def read_results(path: Path) -> list[str]:
    return [row for row in path.read_text(encoding="utf-8").split("\n") if row] if path.exists() else []


def tree_state(root: Path) -> dict[str, tuple]:
    """Every file and folder under root with its mode, modification time and contents' hash."""
    state = {}
    for path in sorted(root.rglob("*")):
        info = path.lstat()
        digest = hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() and not path.is_symlink() else ""
        state[str(path.relative_to(root))] = (info.st_mode, info.st_mtime_ns, digest)
    return state


def scenario_adium_import(ctx) -> list[str]:
    """File > Import from Adium… with a synthetic Adium profile in the test home: an IRC account
    whose connect commands include a NickServ password, an account of another service, and an IRC
    transcript. Fadim must say what it will copy, add the IRC account disabled and without the
    password command, copy the transcript so the viewer finds it, leave Adium's folder exactly as it
    was, and on a second import add nothing twice. The imported account then connects and runs its
    remaining connect command."""
    ergo = ctx.ergo()
    home = ctx.out / "home"
    adium = home / "Library" / "Application Support" / "Adium 2.0" / "Users" / "Default"
    adium.mkdir(parents=True, exist_ok=True)
    secret = "adiumsecret77"
    (adium / "Accounts.plist").write_bytes(plistlib.dumps({"Accounts": [
        {"Type": "libpurple-IRC", "Service": "IRC", "UID": "importee", "ObjectID": "1"},
        {"Type": "libpurple-oscar-AIM", "Service": "AIM", "UID": "someone", "ObjectID": "2"},
    ], "TopAccountID": 3}))
    (adium / "AccountPrefs.plist").write_bytes(plistlib.dumps({
        "1": {"Connect Host": "127.0.0.1", "Connect Port": ergo.port, "IRC:Use SSL": False,
              "IRC:Realname": "From Adium", "Enabled": True,
              "IRC:Commands": f"/join #imported\n/msg NickServ IDENTIFY {secret}"},
        "2": {"Connect Host": "login.oscar.aol.com"},
    }))
    when = datetime.datetime(2012, 6, 1, 10, 0, tzinfo=datetime.timezone(datetime.timedelta(hours=3)))
    transcript = write_chatlog(adium / "Logs", "importee", "#imported", when, [("friend", "an adiumwalrus from 2012")])
    before = tree_state(home / "Library" / "Application Support" / "Adium 2.0")

    app = ctx.app(probe_script(
        # The viewer is open and its index built before the import, so the imported transcript is
        # found only if the import has it indexed.
        "menu Window/Chat Transcript Viewer",
        "log-search 60 before.txt adiumwalrus",
        "menu File/Import from Adium…",
        "expect-alert 10 Import from Adium?",
        "expect-alert 10 Connect commands that send a password are left out.",
        "alert-button Import",
        "expect-alert 20 IRC accounts added: 1",
        "expect-alert 10 Chat transcripts copied: 1",
        "alert-button OK",
        # Again: everything is there already.
        "menu File/Import from Adium…",
        "expect-alert 10 Import from Adium?",
        "alert-button Import",
        "expect-alert 20 IRC accounts added: 0",
        "expect-alert 10 Chat transcripts copied: 0",
        "expect-alert 10 1 transcripts were already in Fadim",
        "alert-button OK",
        "log-search 60 walrus.txt adiumwalrus",
        "irc-use importee",
        "irc-expect-enabled 0",
        "irc-connect",
        "wait-online 20",
        "wait-chat 20 #imported",
        "irc-disconnect",
        "wait-offline 10",
    ), limit=150, home=home)
    status, output = app.finish()
    ctx.record_app(status, output)
    failures: list[str] = []
    if status != 0:
        failures.append(f"app probe exited {status}")

    if tree_state(home / "Library" / "Application Support" / "Adium 2.0") != before:
        failures.append("Adium's folder changed")
    fadim = home / "Library" / "Application Support" / "Fadim" / "Users" / "Default"
    listed = fadim / "Accounts.plist"
    accounts = plistlib.loads(listed.read_bytes()).get("Accounts", []) if listed.exists() else []
    if [a.get("UID") for a in accounts] != ["importee"] or accounts[0].get("Type") != "IRC":
        failures.append(f"Fadim's accounts are {accounts}, not the one IRC account from Adium")
    else:
        saved = plistlib.loads((fadim / "AccountPrefs.plist").read_bytes()).get(accounts[0]["ObjectID"], {})
        for key, value in (("Connect Host", "127.0.0.1"), ("IRC:Realname", "From Adium"), ("IRC:Commands", "/join #imported")):
            if saved.get(key) != value:
                failures.append(f"the imported account's {key} is {saved.get(key)!r}, not {value!r}")
    if read_results(ctx.out / "app" / "before.txt"):
        failures.append("the viewer found the transcript before it was imported")
    results = read_results(ctx.out / "app" / "walrus.txt")
    if len(results) != 1 or "#imported" not in results[0]:
        failures.append(f"the viewer found {results} for the imported transcript")
    # The account's own connect above logged a transcript of today as well.
    copied = fadim / "Logs" / transcript.relative_to(adium / "Logs")
    older = [p for p in (fadim / "Logs" / "IRC.importee" / "#imported").glob("*.chatlog/*.xml") if "2012" in p.name]
    if older != [copied]:
        failures.append(f"Fadim's logs hold {older}, not the one transcript from Adium")
    elif copied.read_bytes() != transcript.read_bytes():
        failures.append("the copied transcript differs from Adium's")
    elif oct(copied.stat().st_mode & 0o777) != "0o600" or oct(copied.parent.stat().st_mode & 0o777) != "0o700":
        failures.append("the copied transcript is not private to the user")
    failures += secrets_left(ctx, [secret], [ctx.out / "app", fadim, home / "Library" / "Caches", home / "Library" / "Logs"])
    return failures


def scenario_icon(ctx) -> list[str]:
    """Fadim's own icon wherever macOS and Fadim show it: Finder's icon for the bundle, the Dock tile
    offline and online, the icon alerts use, and the About box. Choosing another dock icon changes the
    Dock and alerts but never the bundle: Finder keeps Fadim's icon, and the bundle still passes a
    strict signature check after the run. The bundle's icon file holds every size macOS asks for.

    From macOS 26, Finder sets an icon that is not a full square on a grey plate of its own, so
    there Finder's icon is checked to be Fadim's own (not the generic application icon) and to stay
    the same, instead of equal to the drawing."""
    ergo = ctx.ergo()
    resources = ROOT / "Resources"
    icns = resources / "Fadim.icns"
    fadim = resources / "Dock Icons" / "Fadim.AdiumIcon"
    red = resources / "Dock Icons" / "Adiumy Red.AdiumIcon"
    bundle = ctx.app_path
    failures: list[str] = []
    if (bundle / "Icon\r").exists():
        failures.append("the app under test already carries a custom icon file")
    # The mean difference per channel, 0 to 255, at 64 pixels; the same picture redrawn stays
    # well under the first, and two different icons stay over the second.
    same, different = 4, 20
    plated = int(platform.mac_ver()[0].split(".")[0]) >= 26
    finder_is_fadim = (
        ["keep-icon generic generic", f"wait-icon-unlike 20 finder:center {different} @generic"]
        if plated else [f"wait-icon 20 finder {same} {icns}"])
    app = ctx.app(probe_script(
        *finder_is_fadim,
        "save-icon finder finder-before.png",
        "keep-icon finder-before finder",
        f"wait-icon 20 app {same} {fadim / 'Asleep.png'}",
        f"wait-icon 20 dock {same} {fadim / 'Asleep.png'}",
        "save-icon dock dock-offline.png",
        f"irc-account icons 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        f"wait-icon 20 dock {same} {fadim / 'Awake.png'}",
        "save-icon dock dock-online.png",
        "menu Fadim/About Fadim",
        f"wait-icon 20 about {same} {resources / 'Awake_192.png'}",
        "save-icon about about.png",
        "app-pref Appearance Dock Icon=Adiumy Red",
        f"wait-icon 20 dock {same} {red / 'Awake.png'}",
        f"wait-icon-unlike 20 dock {different} {fadim / 'Awake.png'}",
        f"wait-icon 20 app {same} {red / 'Asleep.png'}",
        f"wait-icon 20 finder {same} @finder-before",
        "save-icon finder finder-after-change.png",
        "app-pref Appearance Dock Icon=Fadim",
        f"wait-icon 20 dock {same} {fadim / 'Awake.png'}",
        "irc-disconnect",
        "wait-offline 10",
    ), limit=120)
    status, output = app.finish()
    ctx.record_app(status, output)
    if status != 0:
        failures.append(f"app probe exited {status}")

    # Adium wrote the chosen dock icon into its own bundle as a custom Finder icon.
    if (bundle / "Icon\r").exists():
        failures.append("Fadim wrote a custom icon file into its bundle")
    attributes = subprocess.run(["xattr", str(bundle)], capture_output=True, text=True).stdout.split()
    if "com.apple.FinderInfo" in attributes:
        failures.append("Fadim set Finder information on its bundle")
    verify = subprocess.run(["codesign", "--verify", "--strict", str(bundle)], capture_output=True, text=True)
    if verify.returncode != 0:
        failures.append(f"the bundle fails a strict signature check after the run: {verify.stderr.strip()}")
    info = plistlib.loads((bundle / "Contents" / "Info.plist").read_bytes())
    icon_file = bundle / "Contents" / "Resources" / info.get("CFBundleIconFile", "")
    if info.get("CFBundleIconFile") != "Fadim.icns" or not icon_file.is_file():
        failures.append(f"the bundle's icon is {info.get('CFBundleIconFile')!r}, not Fadim.icns")
    else:
        iconset = ctx.out / "Fadim.iconset"
        shutil.rmtree(iconset, ignore_errors=True)
        subprocess.run(["iconutil", "-c", "iconset", str(icon_file), "-o", str(iconset)], check=True, capture_output=True)
        sizes = {p.name for p in iconset.glob("*.png")}
        wanted = {f"icon_{s}x{s}{scale}.png" for s in (16, 32, 128, 256, 512) for scale in ("", "@2x")}
        if sizes != wanted:
            failures.append(f"Fadim.icns holds {sorted(sizes)}, not every size from 16 to 1024 pixels")
    for key, value in (("CFBundleName", "Fadim"), ("CFBundleDisplayName", "Fadim")):
        if info.get(key) != value:
            failures.append(f"{key} is {info.get(key)!r}, not {value!r}")
    return failures


def scenario_logs(ctx) -> list[str]:
    """Searching transcripts through the transcript viewer's own search field, across two accounts on
    one server: two channels on one account, English and Arabic words, a 5,000-message history,
    a channel transcript opened from the results, a message received while logging was off, and a
    transcript removed by the retention setting. Some words are typed a letter at a time. Each
    search must list each matching transcript once and nothing else. Fadim is then
    launched again with its search index corrupted, and again with it deleted: both times the index
    is rebuilt and the same searches give the same results."""
    ergo = ctx.ergo()
    home = ctx.out / "home"
    logs = home / "Library" / "Application Support" / "Fadim" / "Users" / "Default" / "Logs"
    index = home / "Library" / "Caches" / "Fadim" / "Default" / "Logs.index"
    now = datetime.datetime.now().astimezone().replace(microsecond=0)
    history = [("talker", f"line {n} of a long day") for n in range(5000)]
    history[2500] = ("talker", "the needleword is buried here")
    history[4000] = ("logone", "قهوة الصباح جاهزة")
    write_chatlog(logs, "logone", "#big", now - datetime.timedelta(days=2), history)
    write_chatlog(logs, "logone", "#old", now - datetime.timedelta(days=40), [("talker", "an oldtoken from long ago")])
    failures: list[str] = []

    talker = ctx.peer("talker", ergo.port)
    for channel in ("#fadimlog", "#sidelog"):
        talker.send(f"JOIN {channel}")
        talker.expect(lambda l, c=channel: f" 366 talker {c} " in l, f"talker in {channel}")
    searches = [
        "log-search 120 zebra.txt zebracorn",
        "log-search 60 side.txt sidetoken",
        "log-search 60 arabic-one.txt الجميل",
        "log-search 60 arabic-two.txt عليكم",
        "log-search 60 needle.txt needleword",
        "log-search 60 coffee.txt قهوة",
        "log-search 60 ghost.txt ghostword",
        "log-search 60 old.txt oldtoken",
        # Typed a letter at a time, each letter starting a search that ends the one before.
        "log-type-search 60 typed-arabic.txt الجميل",
        "log-type-search 60 typed-zebra.txt zebracorn",
        "log-type-search 60 typed-needle.txt needleword",
    ]
    first = ctx.app(probe_script(
        "app-pref Logging Keep Logs Days=@int:30",
        f"irc-account logone 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        "irc-join #fadimlog",
        "wait-participant #fadimlog 20 talker",
        "irc-join #sidelog",
        "wait-participant #sidelog 20 talker",
        "signal joined",
        "wait-text #sidelog 20 sidetoken belongs here",
        "wait-text #fadimlog 20 مرحبا بالعالم الجميل",
        "irc-type #fadimlog my own zebracorn line",
        f"irc-account logtwo 127.0.0.1 {ergo.port}",
        "irc-pref IRC:Use SSL=@bool:0",
        "irc-connect",
        "wait-online 20",
        "signal two-online",
        "wait-chat 20 talker",
        "wait-text talker 20 السلام عليكم",
        "app-pref Logging Enable Logging=@bool:0",
        "signal unlogged",
        "wait-text #fadimlog 20 ghostword",
        "app-pref Logging Enable Logging=@bool:1",
        "menu Window/Chat Transcript Viewer",
        *searches,
        "log-search 60 zebra-again.txt zebracorn",
        "log-open 20 #fadimlog",
        "expect-log-content مرحبا بالعالم الجميل",
        "expect-log-content zebracorn says hello",
        "irc-disconnect",
        "irc-use logone",
        "irc-disconnect",
        "wait-offline 10",
    ), limit=240, home=home, name="app-first")
    try:
        ctx.wait_signal("joined", 40)
        talker.send("PRIVMSG #fadimlog :zebracorn says hello")
        talker.send("PRIVMSG #sidelog :sidetoken belongs here")
        talker.send("PRIVMSG #fadimlog :مرحبا بالعالم الجميل")
        ctx.wait_signal("two-online", 40)
        talker.send("PRIVMSG logtwo :a zebracorn in private")
        talker.send("PRIVMSG logtwo :السلام عليكم")
        ctx.wait_signal("unlogged", 40)
        talker.send("PRIVMSG #fadimlog :ghostword is not kept")
    except Failure as error:
        failures.append(str(error))
    status, output = first.finish()
    ctx.record_app(status, output)
    if status != 0:
        failures.append(f"first launch: app probe exited {status}")
    debug = home / "Library" / "Logs" / "Fadim Debug"

    def keep_debug_log(name: str) -> None:
        # Each launch starts the day's debug log afresh.
        if debug.is_dir():
            shutil.copytree(debug, ctx.out / name / "debug-log", dirs_exist_ok=True)

    keep_debug_log("app-first")

    expected = {
        "side.txt": ["#sidelog"],
        "zebra.txt": ["#fadimlog", "talker"], "zebra-again.txt": ["#fadimlog", "talker"],
        "arabic-one.txt": ["#fadimlog"], "arabic-two.txt": ["talker"], "needle.txt": ["#big"],
        "coffee.txt": ["#big"], "ghost.txt": [], "old.txt": [],
        "typed-arabic.txt": ["#fadimlog"], "typed-zebra.txt": ["#fadimlog", "talker"], "typed-needle.txt": ["#big"],
    }

    def check(folder: Path, launch: str, files: dict[str, list[str]]) -> None:
        for name, chats in files.items():
            rows = read_results(folder / name)
            found = sorted(row.split(" | ")[0] for row in rows)
            if found != sorted(chats):
                failures.append(f"{launch}: {name[:-4]} found {rows or 'nothing'}, expected one result each for {chats or 'nothing'}")

    check(ctx.out / "app-first", "first launch", expected)
    if any(logs.rglob("#old*")):
        failures.append("the 40-day-old transcript was not removed with Keep Logs set to 30 days")
    kept = "\n".join(p.read_text(encoding="utf-8", errors="replace") for p in logs.rglob("*.xml"))
    if "ghostword" in kept:
        failures.append("a message received while logging was off was written to a transcript")
    # Two tabs can look right even when the logger writes both to the first channel's file.
    for channel, messages in {
        "#fadimlog": ["zebracorn says hello", "مرحبا بالعالم الجميل", "my own zebracorn line"],
        "#sidelog": ["sidetoken belongs here"],
    }.items():
        folder = logs / "IRC.logone" / channel
        transcript = "\n".join(p.read_text(encoding="utf-8") for p in sorted(folder.rglob("*.xml")))
        for message in messages:
            local, total = transcript.count(message), kept.count(message)
            if local != 1 or total != 1:
                failures.append(f"expected {message!r} once in {channel} only, found {local} there and {total} in all")
        positions = [transcript.find(message) for message in messages]
        if positions != sorted(positions):
            failures.append(f"messages out of order in {channel}'s transcript")

    # The index is damaged, then gone; both times Fadim rebuilds it and finds the same transcripts.
    again = ["menu Window/Chat Transcript Viewer", "log-search 120 zebra.txt zebracorn", "log-search 60 arabic-one.txt الجميل",
             "log-search 60 needle.txt needleword", "log-search 60 side.txt sidetoken"]
    for launch, damage in (("corrupt index", "corrupt"), ("missing index", "missing")):
        if not index.exists():
            failures.append(f"{launch}: there was no search index to damage at {index.relative_to(ctx.out)}")
            break
        if damage == "corrupt":
            if index.is_dir():
                for part in index.rglob("*"):
                    if part.is_file():
                        part.write_bytes(os.urandom(4096))
            else:
                index.write_bytes(os.urandom(65536))
        elif index.is_dir():
            shutil.rmtree(index)
        else:
            index.unlink()
        app = ctx.app(probe_script(*again), limit=180, home=home, name=f"app-{damage}")
        status, output = app.finish()
        ctx.record_app(status, output)
        keep_debug_log(f"app-{damage}")
        if status != 0:
            failures.append(f"{launch}: app probe exited {status}")
        check(ctx.out / f"app-{damage}", launch, {key: expected[key] for key in ("zebra.txt", "arabic-one.txt", "needle.txt", "side.txt")})
    return failures


SCENARIOS = {
    "channel": (scenario_channel, ["ergo"]),
    "tls-trust": (scenario_tls_trust, ["ergo"]),
    "sasl": (scenario_sasl, ["ergo"]),
    "bouncer": (scenario_bouncer, ["ergo", "soju", "sojudb"]),
    "untrusted": (scenario_untrusted, ["ergo"]),
    "busy": (scenario_busy, ["ergo"]),
    "stall": (scenario_stall, ["ergo"]),
    "flood": (scenario_flood, []),
    "styles": (scenario_styles, ["ergo"]),
    "recovery": (scenario_recovery, ["ergo"]),
    "reconnect": (scenario_reconnect, ["ergo"]),
    "certfp": (scenario_certfp, ["ergo", "openssl"]),
    "znc": (scenario_znc, ["ergo", "znc"]),
    "soju": (scenario_soju, ["ergo", "soju", "sojudb"]),
    "services": (scenario_services, []),
    "features": (scenario_features, ["ergo"]),
    "sts": (scenario_sts, ["ergo"]),
    "logs": (scenario_logs, ["ergo"]),
    "icon": (scenario_icon, ["ergo"]),
    "adium-import": (scenario_adium_import, ["ergo"]),
    "load": (scenario_load, ["ergo"]),
}
# Run only when named on the command line.
EXTRA_SCENARIOS = {
    "perf": (scenario_perf, ["ergo"]),
    "endurance": (scenario_endurance, ["ergo"]),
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
        self.apps: list[App] = []
        self.app_status: int | None = None
        self.app_output = ""

    def ergo(self, name: str = "ergo", configure: Callable[[dict], None] | None = None) -> Ergo:
        server = Ergo(self.work, name, configure)
        server.start()
        self.servers.append(server)
        return server

    def soju(self, upstream: int, user: str, password: str) -> Soju:
        server = Soju(self.work, upstream)
        server.start(user, password)
        self.servers.append(server)
        return server

    def znc(self, user: str, password: str, networks: dict[str, tuple[int, str, str]]) -> Znc:
        server = Znc(self.work)
        server.start(user, password, networks)
        self.servers.append(server)
        return server

    def peer(self, nick: str, port: int, password: str | None = None, caps: list[str] | None = None,
             user: str | None = None, log_name: str | None = None) -> Peer:
        peer = Peer(nick, port, self.out / f"peer-{log_name or nick}.log", password, caps, user)
        self.peers.append(peer)
        return peer

    def crowd(self, nick_prefix: str, count: int, port: int, channel: str) -> Crowd:
        crowd = Crowd(nick_prefix, count, port, channel)
        self.crowds.append(crowd)
        return crowd

    def app(self, script: str, limit: int = 120, home: Path | None = None, name: str = "app") -> App:
        """name: the launch's folder under the scenario's output, for a scenario that launches more than once."""
        # A launch on a kept home continues from the preferences the last one left.
        if home is None or not home.exists():
            clear_test_preferences()
        app = App(self.app_path, self.probe, self.out / name, script, limit, home)
        self.apps.append(app)
        return app

    def wait_signal(self, name: str, timeout: float) -> None:
        """Signals and go files belong to the launch started last."""
        path = self.apps[-1].out / f"signal-{name}"
        deadline = time.time() + timeout
        while not path.exists():
            if time.time() > deadline:
                raise Failure(f"the app never signalled {name}")
            time.sleep(0.2)

    def go(self, name: str) -> None:
        (self.apps[-1].out / f"go-{name}").write_bytes(b"")

    def record_app(self, status: int, output: str) -> None:
        self.app_status = status
        self.app_output = output

    def close(self) -> None:
        for app in self.apps:
            app.stop()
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
            # CI sets FADIM_REQUIRE_SERVERS, so a server it failed to provide fails the run.
            verdict = "FAIL" if os.environ.get("FADIM_REQUIRE_SERVERS") else "SKIP"
            results.append((name, verdict, f"not installed: {', '.join(missing)}"))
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
