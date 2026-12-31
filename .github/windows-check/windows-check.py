#!/usr/bin/env python3
"""windows-check: run what the Windows solutions built, with no person and no display, and check the answers.

Modes:

    build-host --engine <tree> --host <dir>
                    compile the three small programs of host/ against the libraries the solutions left in the tree.
                    One program that does not build is one FAIL; the others are still made.
    libraries --engine <tree> --host <dir> --out <dir> [--release <sdk dir>] [--record]
                    digests, LuaFileSystem, LuaSocket, SQLite and markdown, each in every program that carries it.
                    --release   also run the programs of an installed release, and say what differs from the build.
                    --record    a check with no golden is RECORDED (written under <out>/golden), not failed.
                    Each RECORDED file is also printed into the log, between two marker lines:
                        windows-check: file: <name>: <n> lines, sha256 <hex>
                        |<line>|                (each line framed by |, so none starts with :: or ##[)
                        windows-check: file end: <name>
    from-log <log> [--golden <dir>]
                    write the files a saved job log prints, after checking each one's line count and SHA-256. It takes
                    GitHub's time stamps and a byte-order mark; one file that does not match its first line, or a cut
                    block, and nothing is written. --golden defaults to golden/ beside this script.
    assemble --engine <tree> --release <sdk dir> --sdk <dir>
                    an SDK folder as the installer lays it out: the release's files under the ones built here.
    pack --sdk <dir> --out <dir> --label <word> [--android-sdk <dir>] [--ant-launches <n>] <target>...
                    package .github/smoke-build/project with that SDK's CoronaBuilder: win32, html5, android.
    simulator --sdk <dir> --mesa <x86 dir> --out <dir>
                    a try, not a check: start the Simulator on software OpenGL and see whether a project runs.
    selftest        plant wrong answers and see each one fail; needs no Windows.

Every line is `windows-check: <word>: <name>: <detail>`. The words: ok, FAIL, RECORDED (there was nothing to compare
with), KNOWN (fails, and golden/<case>.known-failure.txt says why), UNTESTED (could not run here), info. RECORDED,
KNOWN and UNTESTED are never counted as ok, and the last lines name each of them.

Exit: 0 every check passed; 1 a check failed, or was RECORDED without --record; 2 cannot check; 3 (simulator only) the
Simulator did not run a project.
"""

import argparse
import contextlib
import hashlib
import http.server
import importlib.util
import io
import itertools
import json
import os
import re
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
GITHUB = os.path.dirname(HERE)
SUITE = os.path.join(GITHUB, "lua-api-suite")
SMOKE_BUILD = os.path.join(GITHUB, "scripts", "smoke-build.py")
SMOKE_PROJECT = os.path.join(GITHUB, "smoke-build", "project")
GOLDEN = os.path.join(HERE, "golden")
CRYPTO_CASES = os.path.join(HERE, "vectors", "crypto.txt")
WINDOWS = os.name == "nt"
CASE_SECONDS = 180
PACK_SECONDS = {"win32": 300, "html5": 300, "android": 1500}
SIMULATOR_SECONDS = 60
OUTPUT_TAIL_LINES = 40
CASE_RUNS = itertools.count(1)
NATIVE_DLL = "CoronaLabs.Corona.Native.dll"
PREFERENCES = r"Software\Ansca Corona\Corona Simulator\Preferences"
SUITE_LINE = re.compile(r"(?:SUITE )?(CHECK ([^\s=]+)=(.*)|DONE(?: \d+)?|INFO (.*)|START .*)")

# The Lua cases: the file, and the libraries a program must have to run it. The suite's own cases need nothing changed.
OWN = os.path.join(HERE, "lua")
CASES = {
    "lfs-paths": (os.path.join(OWN, "lfs-paths.lua"), {"lfs"}),
    "sqlite": (os.path.join(OWN, "sqlite.lua"), {"lsqlite3"}),
    "sqlite-answers": (os.path.join(OWN, "sqlite-answers.lua"), {"lsqlite3"}),
    "sqlite-migration": (os.path.join(OWN, "sqlite-migration.lua"), {"lsqlite3"}),
    "sqlite-file": (os.path.join(OWN, "sqlite-file.lua"), {"lsqlite3"}),
    "socket-windows": (os.path.join(OWN, "socket-windows.lua"), {"socket"}),
    "lfs-same": (os.path.join(OWN, "lfs-same.lua"), {"lfs"}),
    "lfs-changed": (os.path.join(OWN, "lfs-changed.lua"), {"lfs"}),
    "socket-same": (os.path.join(OWN, "socket-same.lua"), {"socket"}),
    "socket-changed": (os.path.join(OWN, "socket-changed.lua"), {"socket"}),
    "suite-socket": (os.path.join(SUITE, "cases", "socket", "main.lua"), {"socket"}),
    "suite-library-finalizers": (os.path.join(SUITE, "cases", "library-finalizers", "main.lua"), {"socket", "lfs"}),
}


class CannotCheck(Exception):
    pass


class Checks:
    """Prints one line per check and counts them by word."""

    def __init__(self, quiet=False):
        self.names = {word: [] for word in ("ok", "FAIL", "RECORDED", "KNOWN", "UNTESTED")}
        self.quiet = quiet

    def say(self, word, name, detail=""):
        if word in self.names:
            self.names[word].append(name)
        if not self.quiet:
            print(f"windows-check: {word}: {name}{f': {detail}' if detail else ''}", flush=True)

    def record(self, name, ok, detail=""):
        self.say("ok" if ok else "FAIL", name, detail)
        return ok

    def tail(self, text):
        if text and not self.quiet:
            print("\n".join(f"    {line}" for line in text.splitlines()[-OUTPUT_TAIL_LINES:]), flush=True)

    def finish(self, may_record=False):
        counts = ", ".join(f"{len(names)} {word}" for word, names in self.names.items())
        print(f"windows-check: {counts}")
        for word in ("FAIL", "RECORDED", "KNOWN", "UNTESTED"):
            if self.names[word]:
                print(f"windows-check: {word}: {', '.join(self.names[word])}")
        if self.names["FAIL"] or (self.names["RECORDED"] and not may_record):
            return 1
        if not self.names["ok"] and not self.names["RECORDED"]:
            print("windows-check: nothing was checked")
            return 2
        return 0


# ---------------------------------------------------------------- processes

def stop_tree(process):
    if WINDOWS:
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(process.pid)], capture_output=True)
    if process.poll() is None:
        process.kill()


def run(command, seconds, env=None, cwd=None, stdin=None, on_wait=None):
    """Run a program under a limit; return (exit code or None when it was stopped, output as text).

    The output goes to a file, not a pipe: a grandchild that outlives the program would hold a pipe open for ever."""
    with tempfile.TemporaryFile() as output:
        process = subprocess.Popen(command, stdin=subprocess.PIPE if stdin is not None else subprocess.DEVNULL,
                                   stdout=output, stderr=subprocess.STDOUT, env=env, cwd=cwd)
        if stdin is not None:
            with contextlib.suppress(OSError):
                process.stdin.write(stdin)
                process.stdin.close()
        deadline = time.monotonic() + seconds
        code = None
        while code is None and time.monotonic() < deadline:
            try:
                code = process.wait(1)
            except subprocess.TimeoutExpired:
                if on_wait:
                    on_wait(process)
        if code is None:
            stop_tree(process)
            process.wait()
        output.seek(0)
        return code, output.read().decode("utf-8", "replace")


def ended(code):
    """How a program ended, in words: Windows gives a crash as a large exit code (0xC0000005)."""
    if code is None:
        return "stopped at its time limit"
    if code < 0 or code > 0x7FFFFFFF:
        return f"crashed, {code & 0xFFFFFFFF:#010x}"
    return f"exit {code}"


# ---------------------------------------------------------------- goldens

def read_lines(path):
    with open(path, encoding="utf-8") as f:
        return [line.rstrip("\n") for line in f if line.strip()]


def write_text(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def as_values(lines):
    return dict(line.split("=", 1) for line in lines)


def differences(expected, got):
    lines = []
    for name in sorted(set(expected) | set(got)):
        if expected.get(name) != got.get(name):
            lines.append(f"{name}: expected {expected.get(name)!r}, got {got.get(name)!r}")
    return lines


class Goldens:
    """The expected values of a case: the committed file, or the first program's answers when there is none yet."""

    def __init__(self, folder, out, checks, recording=False):
        self.folder, self.out, self.checks, self.first, self.recording = folder, out, checks, {}, recording

    def known_failure(self, case):
        path = os.path.join(self.folder, f"{case}.known-failure.txt")
        return " ".join(read_lines(path)) if os.path.isfile(path) else ""

    def is_known(self, case, name, problem):
        """Say KNOWN for a listed failure, and FAIL for a listed one that passes, so the list cannot go stale. With
        --record a listed case that passes is compared too, so that its answers are there when the file goes."""
        known = self.known_failure(case)
        if not known:
            return False
        if problem:
            self.checks.say("KNOWN", name, f"{problem}; {known}")
            return True
        self.checks.record(name, False, f"passed, but {case}.known-failure.txt says it fails: delete the file")
        return not self.recording

    def compare(self, case, program, values):
        text = "".join(f"{name}={value}\n" for name, value in sorted(values.items()))
        write_text(os.path.join(self.out, "results", f"{case}.{program}.txt"), text)
        path = os.path.join(self.folder, f"{case}.txt")
        if os.path.isfile(path):
            expected, source = as_values(read_lines(path)), f"golden/{case}.txt"
        elif case in self.first:
            expected, source = self.first[case]
        else:
            self.first[case] = (values, f"the answers of {program}")
            write_text(os.path.join(self.out, "golden", f"{case}.txt"), text)
            self.checks.say("RECORDED", f"{case} in {program}", f"{len(values)} values, no golden to compare with")
            if not self.checks.quiet:
                # Printed at once: a step stopped at its time limit still leaves what it recorded in the log.
                print_file(f"{case}.txt", text.encode("utf-8"))
            return
        wrong = differences(expected, values)
        self.checks.record(f"{case} in {program}", not wrong,
                           f"{len(values)} values as in {source}" if not wrong else
                           f"{len(wrong)} of {len(expected)} differ from {source}")
        self.checks.tail("\n".join(wrong))

    def compare_release(self, case, program, values):
        """A released program answers as the golden does, but for the names listed as changed since the release. A
        listed name that did not change fails too, so the list cannot go stale."""
        path = os.path.join(self.folder, f"{case}.txt")
        expected = as_values(read_lines(path)) if os.path.isfile(path) else self.first.get(case, (None,))[0]
        if expected is None:
            self.checks.say("UNTESTED", f"{case} in {program}", "no build's answers to compare with")
            return
        text = "".join(f"{name}={value}\n" for name, value in sorted(values.items()))
        write_text(os.path.join(self.out, "results", f"{case}.{program}.txt"), text)
        listed_path = os.path.join(self.folder, f"{case}.changed-since-release.txt")
        listed = set(read_lines(listed_path)) if os.path.isfile(listed_path) else set()
        changed = {name for name in set(expected) | set(values) if expected.get(name) != values.get(name)}
        self.checks.record(f"{case} in {program}, against the build", changed == listed,
                           f"{len(changed)} changed, {len(listed)} listed")
        self.checks.tail("\n".join(
            [f"changed and not listed: {line}" for line in differences(values, expected)
             if line.split(":", 1)[0] not in listed] +
            [f"listed and not changed: {name}" for name in sorted(listed - changed)]))


# ---------------------------------------------------------------- recorded files in the job log

FILE_BEGIN = re.compile(r"windows-check: file: ([A-Za-z0-9][A-Za-z0-9._-]*): (\d+) lines, sha256 ([0-9a-f]{64})")
FILE_END = re.compile(r"windows-check: file end: ([A-Za-z0-9][A-Za-z0-9._-]*)")
# GitHub's job log puts a time stamp before each line; `gh run view --log` puts the job and the step before that.
LOG_STAMP = re.compile(r"(?:[^\t]*\t[^\t]*\t)?\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z ")


def print_file(name, data):
    """Print a file, which ends with a line end, so that from-log can write it back byte for byte."""
    text = data.decode("utf-8")
    if text and not text.endswith("\n"):
        raise CannotCheck(f"{name} does not end with a line end")
    lines = text.split("\n")[:-1]
    sys.stdout.write(f"windows-check: file: {name}: {len(lines)} lines, sha256 {hashlib.sha256(data).hexdigest()}\n" +
                     "".join(f"|{line}|\n" for line in lines) + f"windows-check: file end: {name}\n")
    sys.stdout.flush()


def files_in_log(text):
    """{name: bytes} of every file a log prints; CannotCheck at the first one that does not match its first line."""
    files, block = {}, None
    for number, line in enumerate(text.split("\n"), 1):
        line = line.rstrip("\r").lstrip("\ufeff")
        stamp = LOG_STAMP.match(line)
        if stamp:
            line = line[stamp.end():].lstrip("\ufeff")
        if block is None:
            if line.startswith("windows-check: file"):
                begin = FILE_BEGIN.fullmatch(line)
                if not begin:
                    raise CannotCheck(f"line {number} is not the first line of a file: {line[:100]!r}")
                block = (begin.group(1), int(begin.group(2)), begin.group(3), [])
            continue
        name, count, digest, lines = block
        if len(line) >= 2 and line[0] == "|" and line[-1] == "|":
            lines.append(line[1:-1])
            continue
        end = FILE_END.fullmatch(line)
        if not end or end.group(1) != name:
            raise CannotCheck(f"{name}: line {number} is neither one of its lines nor its end: {line[:100]!r}")
        data = "".join(f"{line}\n" for line in lines).encode("utf-8")
        found = hashlib.sha256(data).hexdigest()
        if len(lines) != count or found != digest:
            raise CannotCheck(f"{name}: {len(lines)} lines, sha256 {found}; its first line says {count}, {digest}")
        if name in files:
            raise CannotCheck(f"{name} is printed twice")
        files[name] = data
        block = None
    if block:
        raise CannotCheck(f"{block[0]}: the log ends inside it")
    if not files:
        raise CannotCheck("the log prints no file")
    return files


def from_log(args):
    """Write the golden files a saved job log prints; with one that does not match, write none."""
    with open(args.log, "rb") as f:
        data = f.read()
    try:
        files = files_in_log(data.decode("utf-8-sig"))
    except (CannotCheck, UnicodeDecodeError) as error:
        print(f"windows-check: FAIL: from-log: {error}; nothing was written")
        return 1
    os.makedirs(args.golden, exist_ok=True)
    for name, content in sorted(files.items()):
        with open(os.path.join(args.golden, name), "wb") as f:
            f.write(content)
        lines = content.count(b"\n")
        print(f"windows-check: ok: from-log: {name}: {lines} lines written")
    return 0


# ---------------------------------------------------------------- the Lua cases

class FixtureHandler(http.server.BaseHTTPRequestHandler):
    """The one file the suite's socket case asks for (lua-api-suite.py serves the same)."""

    def do_GET(self):
        body = b"golden\n" if self.path == "/fixture.txt" else None
        if body is None:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


@contextlib.contextmanager
def fixture_server():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        yield server.server_address[1]
    finally:
        server.shutdown()
        server.server_close()


def parse_suite(text):
    """The CHECK values, and why the output cannot be trusted ("" when it can)."""
    values, problems, done = {}, [], False
    for line in text.splitlines():
        match = SUITE_LINE.fullmatch(line.rstrip("\r"))
        if not match:
            continue
        if match.group(2):
            if match.group(2) in values:
                problems.append(f"{match.group(2)} printed twice")
            values[match.group(2)] = match.group(3)
        elif match.group(1).startswith("DONE"):
            done = True
        elif match.group(4) and match.group(4).startswith("error: "):
            problems.append(match.group(4))
    if not done:
        problems.append("no DONE line")
    if not values:
        problems.append("no CHECK line")
    return values, "; ".join(problems)


def run_lua_case(program, case, work, port, arguments=()):
    """Run one case in one program; return (values, problem, output)."""
    path = CASES[case][0]
    # A new folder for each run: on Windows a stopped program can still hold the last one.
    folder = os.path.join(work, f"case{next(CASE_RUNS):04d}")
    os.makedirs(folder)
    result = folder + ".txt"
    command = [*program["command"], os.path.join(OWN, "run.lua"), path, case, program["libraries"], folder, result,
               f"harness={os.path.join(SUITE, 'harness.lua')}", f"port={port}", *arguments]
    env = dict(os.environ, **program.get("env", {}))
    env["PATH"] = os.pathsep.join([*program.get("path", []), env.get("PATH", "")])
    code, output = run(command, CASE_SECONDS, env=env, cwd=folder)
    text = ""
    if os.path.isfile(result):
        with open(result, encoding="utf-8", errors="backslashreplace") as f:
            text = f.read()
    values, problem = parse_suite(text)
    if code != 0:
        problem = "; ".join(filter(None, [ended(code), problem]))
    return values, problem, output


def check_lua_cases(programs, goldens, checks, work, plant=True):
    with fixture_server() as port:
        for program in programs:
            missing = [path for path in program["needs"] if not os.path.exists(path)]
            for case, (_, needed) in CASES.items():
                if not needed <= program["has"]:
                    continue
                name = f"{case} in {program['name']}"
                if missing:
                    # A build output that is not there is a failure of the build's check; a release's is not ours.
                    checks.say("UNTESTED" if program["release"] else "FAIL", name, f"no {missing[0]}")
                    continue
                values, problem, output = run_lua_case(program, case, work, port)
                if goldens.is_known(case, name, problem):
                    continue
                if problem:
                    checks.record(name, False, problem)
                    checks.tail(output)
                    continue
                if program["release"]:
                    goldens.compare_release(case, program["name"], values)
                else:
                    goldens.compare(case, program["name"], values)
                if plant:
                    planted, _, _ = run_lua_case(program, case, work, port, ["plant=yes"])
                    count = len(differences(values, planted))
                    checks.record(f"{name}, planted wrong answer", count == 1, f"{count} of {len(values)} seen")


def check_sqlite_exchange(programs, checks, work):
    """Each program writes a database, with and without a write-ahead log, and every other one reads it."""
    able = [p for p in programs if "lsqlite3" in p["has"] and not [n for n in p["needs"] if not os.path.exists(n)]]
    if len({p["release"] for p in able}) < 2:
        checks.say("UNTESTED", "sqlite, databases read across versions", "needs a program of each version")
    reference = None
    for index, writer in enumerate(able):
        for log in ("no", "yes"):
            path = os.path.join(work, f"exchange-{index}-{log}.db")
            _, problem, output = run_lua_case(writer, "sqlite", work, 0, [f"write={path}", f"wal={log}"])
            label = f"sqlite written by {writer['name']}, log {log}"
            if problem:
                checks.record(label, False, problem)
                checks.tail(output)
                continue
            for reader in able:
                values, problem, output = run_lua_case(reader, "sqlite", work, 0, [f"read={path}"])
                reference = reference or values
                wrong = differences(reference, values)
                checks.record(f"{label}, read by {reader['name']}", not problem and not wrong,
                              problem or f"{len(values)} values")
                checks.tail("\n".join(wrong) or (output if problem else ""))
            # A third reader that shares no code with the engine's copies.
            with contextlib.closing(sqlite3.connect(path)) as db:
                found = db.execute("PRAGMA integrity_check").fetchone()[0], \
                    db.execute("SELECT count(*) FROM kinds").fetchone()[0]
            checks.record(f"{label}, read by Python's SQLite {sqlite3.sqlite_version}", found == ("ok", 504), str(found))


# ---------------------------------------------------------------- digests and markdown

def read_crypto_cases():
    """[(case without its answer, name, answer)]."""
    cases = []
    for line in read_lines(CRYPTO_CASES):
        case, _, answer = line.rpartition("|")
        cases.append((case, case.split("|", 1)[0], answer))
    return cases


def run_crypto(program, cases):
    code, output = run([program], CASE_SECONDS, stdin="".join(case + "\n" for case, _, _ in cases).encode())
    values = as_values(line.strip() for line in output.splitlines() if "=" in line)
    return values, "" if code == 0 else ended(code), output


def check_crypto(program, checks):
    if not os.path.isfile(program):
        checks.record("digests", False, f"no {program}")
        return
    cases = read_crypto_cases()
    values, problem, output = run_crypto(program, cases)
    if problem:
        checks.record("digests run", False, problem)
        checks.tail(output)
    for algorithm in ("md4", "md5", "sha1", "sha224", "sha256", "sha384", "sha512"):
        for kind, prefix in (("digest", f"{algorithm}."), ("hmac", f"hmac.{algorithm}.")):
            expected = {name: answer for _, name, answer in cases if name.startswith(prefix)}
            wrong = differences(expected, {name: values.get(name) for name in expected})
            checks.record(f"{kind} {algorithm}", bool(expected) and not wrong,
                          f"{len(expected) - len(wrong)} of {len(expected)}")
            checks.tail("\n".join(wrong[:5]))
    # The same program, asked for something else: every answer must now be seen as wrong.
    changed = [(case + "00" if "*" not in case.rsplit("|", 1)[1] else case + "1", name, answer)
               for case, name, answer in cases]
    values, _, _ = run_crypto(program, changed)
    right = sum(values.get(name) == answer for _, name, answer in changed)
    checks.record("digests, planted wrong data", len(values) == len(changed) and right == 0,
                  f"{right} of {len(changed)} passed by accident")


def run_markdown(program, folder):
    files = sorted(name for name in os.listdir(folder) if name.endswith(".md"))
    code, output = run([program, *(os.path.join(folder, name) for name in files)], CASE_SECONDS)
    values = {}
    for index, part in enumerate(re.split(r"^== \d+\n", output, flags=re.M)[1:]):
        values[files[index]] = part
    return values, "" if code == 0 and len(values) == len(files) else ended(code)


def read_markdown_golden():
    with open(os.path.join(GOLDEN, "markdown.json"), encoding="utf-8") as f:
        return json.load(f)


def check_markdown(program, checks, work):
    if not os.path.isfile(program):
        checks.record("markdown", False, f"no {program}")
        return
    folder = os.path.join(HERE, "markdown")
    golden = read_markdown_golden()
    values, problem = run_markdown(program, folder)
    if problem:
        checks.record("markdown run", False, problem)
    for name in sorted(golden):
        checks.record(f"markdown {name}", values.get(name) == golden[name])
        if values.get(name) != golden[name]:
            checks.tail("\n".join(differences({name: golden[name]}, {name: values.get(name)})))
    copy = os.path.join(work, "markdown")
    shutil.copytree(folder, copy)
    for name in golden:
        with open(os.path.join(copy, name), "ab") as f:
            f.write(b"\n\nplanted")
    values, _ = run_markdown(program, copy)
    right = [name for name in golden if values.get(name) == golden[name]]
    checks.record("markdown, planted text", not right, f"{len(right)} passed by accident")


# ---------------------------------------------------------------- the shipped DLL's exports

def pe_exports(path):
    """(machine, export names) of a DLL, read from the file itself."""
    with open(path, "rb") as f:
        data = f.read()
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[:2] != b"MZ" or data[pe:pe + 4] != b"PE\0\0":
        raise CannotCheck(f"{path} is not a Windows program")
    machine, sections = struct.unpack_from("<HH", data, pe + 4)
    optional = pe + 24
    directories = optional + (112 if struct.unpack_from("<H", data, optional)[0] == 0x20B else 96)
    table = optional + struct.unpack_from("<H", data, pe + 20)[0]

    def offset(address):
        for i in range(sections):
            size, start, raw_size, raw = struct.unpack_from("<IIII", data, table + 40 * i + 8)
            if start <= address < start + max(size, raw_size):
                return address - start + raw
        raise CannotCheck(f"{path}: address {address:#x} is in no section")

    address = struct.unpack_from("<I", data, directories)[0]
    if not address:
        return machine, []
    count, _, names = struct.unpack_from("<III", data, offset(address) + 24)
    found = []
    for i in range(count):
        at = offset(struct.unpack_from("<I", data, offset(names) + 4 * i)[0])
        found.append(data[at:data.index(b"\0", at)].decode("ascii", "replace"))
    return machine, sorted(found)


def check_exports(path, goldens, checks):
    """What a plugin can link to. One name more or less is a change of the product."""
    if not os.path.isfile(path):
        checks.record("exports", False, f"no {path}")
        return
    machine, names = pe_exports(path)
    checks.record(f"{NATIVE_DLL} is x86", machine == 0x14C, f"machine {machine:#x}, {len(names)} names")
    goldens.compare("exports", NATIVE_DLL, {name: "exported" for name in names})


# ---------------------------------------------------------------- libraries

def find_release(root):
    """The folder of an administrative install that holds the Simulator; the folders above it depend on the MSI."""
    for folder, _, files in os.walk(root):
        if "Corona Simulator.exe" in files:
            return folder
    raise CannotCheck(f"no Corona Simulator.exe under {root}")


def program(name, command, libraries, has, needs, is_release=False, path=(), env=None):
    return {"name": name, "command": command, "libraries": libraries, "has": set(has), "needs": needs,
            "release": is_release, "path": list(path), "env": env or {}}


def windows_programs(engine, host):
    """Every built program that can run a Lua file, and which copies of the libraries it carries."""
    bin_dir = os.path.join(engine, "platform", "windows", "Bin")
    corona = os.path.join(bin_dir, "Corona")
    native = os.path.join(corona, NATIVE_DLL)
    lua = os.path.join(bin_dir, "Lua", "lua.exe")
    builder_env = {"CORONA_PATH": corona + os.sep}

    host_lua = os.path.join(host, "check-lua.exe")
    return [
        program("check-lua.exe", [host_lua], "built-in", {"lfs", "lsqlite3", "socket"}, [host_lua],
                path=[os.path.join(bin_dir, "Lua")]),
        program("lua.exe with lfs.dll", [lua], f"folder:{corona}", {"lfs"}, [lua, os.path.join(corona, "lfs.dll")]),
        program(f"lua.exe with {NATIVE_DLL}", [lua], f"dll:{native}", {"lfs", "lsqlite3"}, [lua, native], path=[corona]),
        program("CoronaBuilder.exe", [os.path.join(corona, "CoronaBuilder.exe"), "build", "--lua"], "global", {"lfs"},
                [os.path.join(corona, "CoronaBuilder.exe")], env=builder_env),
    ]


def release_programs(release, work):
    """The same for an installed release."""
    tools = os.path.join(release, "Native", "Corona", "win", "bin")
    lua, builder = os.path.join(tools, "lua.exe"), os.path.join(tools, "CoronaBuilder.exe")
    # The release keeps the DLL of an app inside the zip its Windows apps are made from.
    app = os.path.join(work, "release-app")
    with zipfile.ZipFile(os.path.join(release, "Resources", "AppTemplates", "Win32", "Template.zip")) as archive:
        archive.extractall(app)
    native = os.path.join(app, NATIVE_DLL)
    return [
        program("the release's lfs.dll", [lua], f"folder:{tools}", {"lfs"}, [lua, os.path.join(tools, "lfs.dll")], True),
        program(f"the release's {NATIVE_DLL}", [lua], f"dll:{native}", {"lfs", "lsqlite3"}, [lua, native], True,
                path=[app]),
        program("the release's CoronaBuilder.exe", [builder, "build", "--lua"], "global", {"lfs"}, [builder], True,
                env={"CORONA_PATH": release + os.sep}),
    ]


@contextlib.contextmanager
def work_folder():
    """A temporary folder whose removal cannot hide a result: on Windows a stopped program may still hold a file."""
    folder = tempfile.mkdtemp(prefix="wc")
    try:
        # The long spelling: a runner's TEMP is C:\Users\RUNNER~1, and the cases compare paths.
        yield os.path.realpath(folder)
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def libraries(args):
    checks = Checks()
    out = os.path.abspath(args.out)
    goldens = Goldens(GOLDEN, out, checks, args.record)
    with work_folder() as work:
        programs = windows_programs(os.path.abspath(args.engine), os.path.abspath(args.host))
        if args.release:
            # A release that cannot be used is one FAIL; the build is still checked.
            guarded("the release", lambda: programs.extend(release_programs(find_release(args.release), work)), checks)
        else:
            checks.say("UNTESTED", "the release's programs", "no release here: the build was not compared with it")
        for name, check in (
                ("digests", lambda: check_crypto(os.path.join(args.host, "check-crypto.exe"), checks)),
                ("markdown", lambda: check_markdown(os.path.join(args.host, "check-markdown.exe"), checks, work)),
                ("Lua cases", lambda: check_lua_cases(programs, goldens, checks, work)),
                ("SQLite exchange", lambda: check_sqlite_exchange(programs, checks, work)),
                ("exports", lambda: check_exports(
                    os.path.join(args.engine, "platform", "windows", "Bin", "Corona", NATIVE_DLL), goldens, checks))):
            guarded(name, check, checks)
    return checks.finish(args.record)


def guarded(name, check, checks):
    """One group that breaks is one FAIL; the groups after it still run."""
    try:
        check()
    except Exception as error:  # noqa: BLE001 - whatever it was, the next group must run
        checks.record(name, False, f"{type(error).__name__}: {error}")


def build_host(args):
    checks = Checks()
    host = os.path.abspath(args.host)
    os.makedirs(host, exist_ok=True)
    for name in ("crypto", "markdown", "lua"):
        code, output = run(["cmd", "/d", "/c", os.path.join(HERE, "host", "build.cmd"), name,
                            os.path.abspath(args.engine), host], 600)
        made = os.path.isfile(os.path.join(host, f"check-{name}.exe"))
        checks.record(f"build check-{name}.exe", code == 0 and made, ended(code))
        if code != 0 or not made:
            checks.tail(output)
    return checks.finish()


# ---------------------------------------------------------------- an SDK folder

def assemble(args):
    """What the installer's pre-build does (Corona.SDK.Installer.wixproj), on top of a release: the release gives the
    parts this machine does not build (the Android library and template, webtemplate.zip, jre), the build the rest."""
    release, sdk = find_release(args.release), os.path.abspath(args.sdk)
    built = os.path.join(os.path.abspath(args.engine), "platform", "windows", "Bin")
    if not os.path.isfile(os.path.join(built, "Corona", "Corona Simulator.exe")):
        raise CannotCheck(f"no Corona Simulator.exe in {built}\\Corona")
    shutil.copytree(release, sdk)
    named = shutil.ignore_patterns("*.exp", "*.ilk", "*.lib", "*.pdb", "lfs.dll", "CoronaBuilder.exe", "Native", "jre")

    def skip(folder, names):
        # webtemplate.zip and its like are empty files in the repository: the release's own must stay.
        empty = {name for name in names if os.path.isfile(os.path.join(folder, name))
                 and os.path.getsize(os.path.join(folder, name)) == 0}
        return named(folder, names) | empty

    shutil.copytree(os.path.join(built, "Corona"), sdk, ignore=skip, dirs_exist_ok=True)
    tools = os.path.join(sdk, "Native", "Corona", "win", "bin")
    replaced = 0
    for folder, names in (("Corona", ("lfs.dll", "CoronaBuilder.exe")), ("Lua", ("lua.exe", "lua.dll", "luac.exe"))):
        for name in names:
            shutil.copy2(os.path.join(built, folder, name), tools)
            replaced += 1
    kept = [os.path.relpath(os.path.join(folder, name), sdk).replace(os.sep, "/") for folder, _, names in os.walk(sdk) for name in names
            if name.lower().endswith((".exe", ".dll")) and "jre" not in folder.split(os.sep)
            and same_file(os.path.join(folder, name), os.path.join(release, os.path.relpath(folder, sdk), name))]
    print(f"windows-check: info: assemble: {replaced} tools replaced; {len(kept)} programs are the release's own files")
    print("\n".join(f"    {name}" for name in sorted(kept)))
    return 0


def file_hash(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for part in iter(lambda: f.read(1 << 20), b""):
            digest.update(part)
    return digest.hexdigest()


def same_file(one, other):
    return os.path.isfile(other) and os.path.getsize(one) == os.path.getsize(other) and file_hash(one) == file_hash(other)


# ---------------------------------------------------------------- packaging

@contextlib.contextmanager
def preference(name, value):
    """Set one of the Simulator's preferences (the registry; CoronaBuilder reads the same ones), and put it back."""
    import winreg
    kind = winreg.REG_SZ if isinstance(value, str) else winreg.REG_DWORD
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, PREFERENCES, 0, winreg.KEY_ALL_ACCESS) as key:
        try:
            before = winreg.QueryValueEx(key, name)
        except FileNotFoundError:
            before = None
        winreg.SetValueEx(key, name, 0, kind, value)
        try:
            yield
        finally:
            try:
                if before:
                    winreg.SetValueEx(key, name, 0, before[1], before[0])
                else:
                    with contextlib.suppress(FileNotFoundError):
                        winreg.DeleteValue(key, name)
            except OSError as error:
                print(f"windows-check: info: preference {name} was not put back: {error}", flush=True)


def lua_table(values):
    def text(value):
        if isinstance(value, (int, bool)):
            return str(value).lower()
        return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'
    return "return { " + ", ".join(f"{key} = {text(value)}" for key, value in sorted(values.items())) + " }\n"


PACKS = {
    "win32": {"params": {"exeFileName": "Smoke", "companyName": "Example", "appDescription": "Smoke",
                         "copyright": "Example", "versionString": "1.2.3.4"}, "output": "Smoke.win32"},
    "html5": {"params": {}, "output": "Smoke.html5"},
    "android": {"params": {"androidAppPackage": "com.example.smoke"}, "output": "Smoke.apk"},
}


def link_folder(link, target):
    done = subprocess.run(["cmd", "/d", "/c", "mklink", "/J", link, target], capture_output=True, text=True)
    if done.returncode != 0:
        raise CannotCheck(f"cannot link {link}: {done.stderr.strip()}")


def pack_environment(sdk, work, android_sdk):
    """CoronaBuilder and the Android template find everything from CORONA_PATH, APPDATA and TEMP. TEMP is short: the
    web packager keeps its folder's path in 128 bytes."""
    env = dict(os.environ, CORONA_PATH=sdk + os.sep, APPDATA=os.path.join(work, "a"), TEMP=os.path.join(work, "t"))
    env["TMP"] = env["TEMP"]
    # What the packaging picks must come from the SDK folder, not from the machine.
    for name in ("JAVA_HOME", "ANDROID_HOME", "ANDROID_SDK_ROOT", "DEBUG_BUILD_PROCESS"):
        env.pop(name, None)
    os.makedirs(env["TEMP"])
    if android_sdk:
        # The template's setup.bat fixes this place. Only the packages are linked, one by one, so that nothing is
        # written into the machine's own SDK.
        place = os.path.join(env["APPDATA"], "Corona Labs", "Corona Simulator", "Android Build", "sdk")
        os.makedirs(place)
        for name in ("platforms", "build-tools", "platform-tools"):
            link_folder(os.path.join(place, name), os.path.join(android_sdk, name))
    else:
        os.makedirs(env["APPDATA"])
    return env


def listed_files(output):
    """{name: sha256} of a package, folder or zip."""
    if os.path.isdir(output):
        return {os.path.relpath(os.path.join(folder, name), output).replace(os.sep, "/"):
                file_hash(os.path.join(folder, name)) for folder, _, names in os.walk(output) for name in names}
    with zipfile.ZipFile(output) as archive:
        return {name: hashlib.sha256(archive.read(name)).hexdigest() for name in archive.namelist()}


def verify_win32(output, sdk, checks):
    exe = os.path.join(output, "Smoke.exe")
    if checks.record("win32 Smoke.exe", os.path.isfile(exe)):
        machine, _ = pe_exports(exe)
        checks.record("win32 Smoke.exe is x86", machine == 0x14C, f"machine {machine:#x}")
        with open(exe, "rb") as f:
            data = f.read()
        checks.record("win32 Smoke.exe names the app", "Smoke".encode("utf-16-le") in data and
                      "1.2.3.4".encode("utf-16-le") in data, "name and version in its version resource")
    files = listed_files(output)
    with zipfile.ZipFile(os.path.join(sdk, "Resources", "AppTemplates", "Win32", "Template.zip")) as template:
        for name in sorted(template.namelist()):
            plain = name.replace("\\", "/")
            if plain.lower().endswith(".dll"):
                checks.record(f"win32 {plain}", files.get(plain) == hashlib.sha256(template.read(name)).hexdigest(),
                              "the template's own file")
    checks.record("win32 no template exe", "Corona.App.exe" not in files)
    check_car("win32 resource.car", os.path.join(output, "Resources", "resource.car"), checks)


def check_car(name, path, checks):
    data = b""
    if os.path.isfile(path):
        with open(path, "rb") as f:
            data = f.read()
    checks.record(name, data.startswith(b"rac\x01") and b"main.lu" in data, f"{len(data)} bytes, holds main.lu")


def verify_html5(output, sdk, checks):
    for name in ("index.html", "index-debug.html", "index-nosplash.html", "Smoke.data", "Smoke.bin"):
        checks.record(f"html5 {name}", os.path.isfile(os.path.join(output, name)))
    with zipfile.ZipFile(os.path.join(output, "Smoke.bin")) as archive:
        wasm, js = archive.read("Smoke.wasm"), archive.read("Smoke.js").decode("utf-8", "replace")
    checks.record("html5 Smoke.wasm", wasm.startswith(b"\0asm"))
    checks.record("html5 Smoke.js names /resource.car", '"filename":"/resource.car"' in js)
    checks.record("html5 Smoke.js has no placeholder", not re.search(r"CORONA_\w*PLACEHOLDER", js))


def verify_android(output, sdk, checks):
    spec = importlib.util.spec_from_file_location("smoke_build", SMOKE_BUILD)
    smoke = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(smoke)
    smoke.verify_apk(output, sdk, checks)


def tool_lines(output):
    """The commands CoronaBuilder says it runs when its debugBuildProcess preference is 2 or more."""
    return [line.strip() for line in output.splitlines() if re.search(r"(Prepackage|Build): running: ", line)]


def pack(args):
    checks = Checks()
    sdk = find_release(args.sdk)
    builder = os.path.join(sdk, "Native", "Corona", "win", "bin", "CoronaBuilder.exe")
    out = os.path.abspath(args.out)
    # Not under the user's temporary folder: that path alone can be 40 characters.
    work = tempfile.mkdtemp(prefix="wc", dir=os.environ.get("SystemDrive", "C:") + os.sep)
    try:
        project = os.path.join(work, "project")
        shutil.copytree(SMOKE_PROJECT, project)
        env = pack_environment(sdk, work, args.android_sdk)
        for target in args.targets:
            guarded(f"{target} pack", lambda: pack_one(target, args, sdk, builder, project, work, out, env, checks), checks)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    return checks.finish()


def pack_one(target, args, sdk, builder, project, work, out, env, checks):
    spec = PACKS[target]
    destination = os.path.join(work, "out", target)
    os.makedirs(destination)
    params = dict(spec["params"], platform=target, appName="Smoke", appVersion="1.0", projectPath=project,
                  dstPath=destination)
    params_path = os.path.join(work, f"{target}.lua")
    write_text(params_path, lua_table(params))
    started = time.monotonic()
    with preference("debugBuildProcess", "2"):
        code, output = run([builder, "build", "--lua", params_path], PACK_SECONDS[target], env=env, cwd=work)
    seconds = round(time.monotonic() - started)
    write_text(os.path.join(out, f"{args.label}-{target}.log"), output)
    made = os.path.join(destination, spec["output"])
    if not checks.record(f"{target} pack", code == 0 and os.path.exists(made), f"{ended(code)}, {seconds} s"):
        checks.tail(output)
        return
    files = listed_files(made)
    write_text(os.path.join(out, f"{args.label}-{target}.files.txt"),
               "".join(f"{digest}  {name}\n" for name, digest in sorted(files.items())))
    {"win32": verify_win32, "html5": verify_html5, "android": verify_android}[target](made, sdk, checks)
    if target == "android":
        lines = tool_lines(output)
        for line in lines:
            checks.say("info", "command", line)
        java = os.path.join(sdk, "jre", "bin", "java.exe")
        checks.say("info", "the SDK's java", run([java, "-version"], 60)[1].replace("\n", " / ") if os.path.isfile(java)
                   else "no jre folder")
        ant = sum("org.apache.tools.ant.launch.Launcher" in line for line in lines)
        checks.record("android ant launches", ant == args.ant_launches, f"{ant}, expected {args.ant_launches}")
        checks.record("android gradle launches", sum("gradlew.bat" in line for line in lines) == 1)


# ---------------------------------------------------------------- the Simulator, a try

def windows_of(pid):
    """The titles and texts of a process's visible windows: what a dialog says, without a picture."""
    import ctypes
    from ctypes import wintypes
    user32 = ctypes.WinDLL("user32")
    callback = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    found = []

    def text_of(window):
        buffer = ctypes.create_unicode_buffer(1024)
        # WM_GETTEXT through SendMessageTimeout: a hung window must not hang this program.
        user32.SendMessageTimeoutW(window, 0x000D, 1024, buffer, 0x0002, 500, None)
        return buffer.value.strip()

    @callback
    def on_child(window, _):
        text = text_of(window)
        if text and user32.IsWindowVisible(window):
            found[-1].append(text)
        return True

    @callback
    def on_window(window, _):
        owner = wintypes.DWORD()
        user32.GetWindowThreadProcessId(window, ctypes.byref(owner))
        if owner.value == pid and user32.IsWindowVisible(window):
            kind = ctypes.create_unicode_buffer(256)
            user32.GetClassNameW(window, kind, 256)
            found.append([kind.value, text_of(window)])
            user32.EnumChildWindows(window, on_child, 0)
        return True

    user32.EnumWindows(on_window, 0)
    return found


SCREENSHOT = """
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$area = [System.Windows.Forms.SystemInformation]::VirtualScreen
$picture = New-Object System.Drawing.Bitmap $area.Width, $area.Height
[System.Drawing.Graphics]::FromImage($picture).CopyFromScreen($area.Location, [System.Drawing.Point]::Empty, $area.Size)
$picture.Save($args[0])
"""


def take_screenshot(path, work):
    script = os.path.join(work, "screenshot.ps1")
    write_text(script, SCREENSHOT)
    run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", script, path], 60)


def simulator(args):
    """Copy the SDK, put Mesa's two DLLs beside the Simulator, start a project that prints a line and exits 7."""
    sdk, out = find_release(args.sdk), os.path.abspath(args.out)
    os.makedirs(out, exist_ok=True)
    seen, facts = [], []
    with work_folder() as work:
        copy = os.path.join(work, "sdk")
        shutil.copytree(sdk, copy, ignore=shutil.ignore_patterns("Native", "jre", "Sample Code"))
        for name in ("opengl32.dll", "libgallium_wgl.dll", "dxil.dll"):
            source = os.path.join(args.mesa, name)
            if os.path.isfile(source):
                shutil.copy2(source, copy)
            elif name != "dxil.dll":
                raise CannotCheck(f"no {name} in {args.mesa}")
        project = os.path.join(work, "project")
        os.makedirs(project)
        write_text(os.path.join(project, "main.lua"),
                   'print("simulator-try: " .. system.getInfo("platform") .. " " .. system.getInfo("build"))\n'
                   'print("simulator-try: " .. tostring(system.getInfo("GL_RENDERER")))\n'
                   'Runtime:addEventListener("enterFrame", function() print("simulator-try: frame") os.exit(7) end)\n')
        env = dict(os.environ, GALLIUM_DRIVER="llvmpipe", LIBGL_ALWAYS_SOFTWARE="1", CORONA_PATH=copy + os.sep)
        started = time.monotonic()

        def watch(process):
            for window in windows_of(process.pid):
                if window not in seen:
                    seen.append(window)
                    print(f"windows-check: info: window after {time.monotonic() - started:.0f} s: {window}", flush=True)
            if len(facts) < 3 and time.monotonic() - started > (5, 20, SIMULATOR_SECONDS - 5)[len(facts)]:
                facts.append(os.path.join(out, f"screen-{len(facts) + 1}.png"))
                take_screenshot(facts[-1], work)

        # 0 there means "the last run crashed" and opens a dialog; a run ended by os.exit leaves 0 behind.
        with preference("lastRunSucceeded", 1), preference("ShowRuntimeErrors", 0):
            code, output = run([os.path.join(copy, "Corona Simulator.exe"), "-no-console", "-allowLuaExit", project],
                               args.seconds, env=env, cwd=copy, on_wait=watch)
    write_text(os.path.join(out, "simulator.log"), output)
    print("\n".join(f"    {line}" for line in output.splitlines()[-OUTPUT_TAIL_LINES:]))
    worked = code == 7 and "simulator-try: frame" in output
    reason = f"{ended(code)}; " + ("it drew a frame" if "simulator-try: frame" in output else
                                   "the project printed but drew no frame" if "simulator-try:" in output else
                                   "the project printed nothing") + \
             (f"; windows seen: {[w[:3] for w in seen]}" if seen and not worked else "")
    print(f"windows-check: {'the Simulator ran a project' if worked else 'UNTESTED: the Simulator did not run'}: {reason}")
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
            f.write(f"worked={'yes' if worked else 'no'}\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f:
            f.write(f"Simulator on software OpenGL: {'ran a project' if worked else '**did not run**, so nothing that needs it was tested'} ({reason})\n")
    return 0 if worked else 3


# ---------------------------------------------------------------- selftest

def expect(name, got, wanted, wrong):
    ok = got == wanted
    print(f"windows-check: selftest {'ok' if ok else 'FAIL'}: {name}{'' if ok else f': got {got!r}, wanted {wanted!r}'}")
    if not ok:
        wrong.append(name)


def selftest(args):
    """Each comparison against a right answer, a wrong one, and one that is missing."""
    wrong = []
    good = "SUITE START x\nSUITE CHECK a=1\nSUITE CHECK b=two words\nSUITE DONE\n"
    expect("a whole case is read", parse_suite(good), ({"a": "1", "b": "two words"}, ""), wrong)
    expect("no DONE line", parse_suite(good.replace("SUITE DONE\n", ""))[1], "no DONE line", wrong)
    expect("a name twice", parse_suite(good.replace("b=", "a="))[1], "a printed twice", wrong)
    expect("no output", parse_suite("")[1], "no DONE line; no CHECK line", wrong)
    expect("an error line", bool(parse_suite("SUITE INFO error: x\n" + good)[1]), True, wrong)
    expect("Windows line ends", parse_suite(good.replace("\n", "\r\n"))[1], "", wrong)

    with tempfile.TemporaryDirectory() as folder:
        def words(golden, runs, listed=None, record=False):
            shutil.rmtree(folder)
            os.makedirs(folder)
            if golden is not None:
                write_text(os.path.join(folder, "c.txt"), golden)
            if listed is not None:
                write_text(os.path.join(folder, "c.changed-since-release.txt"), listed)
            checks = Checks(quiet=True)
            goldens = Goldens(folder, os.path.join(folder, "out"), checks)
            for method, values in runs:
                getattr(goldens, method)("c", method, values)
            with contextlib.redirect_stdout(None):
                code = checks.finish(record)
            return [word for word, names in checks.names.items() for _ in names], code

        one, two = {"a": "1", "b": "2"}, {"a": "1", "b": "3"}
        text = "a=1\nb=2\n"
        expect("equal to the golden", words(text, [("compare", one)]), (["ok"], 0), wrong)
        expect("a value differs", words(text, [("compare", two)]), (["FAIL"], 1), wrong)
        expect("a value is missing", words(text, [("compare", {"a": "1"})]), (["FAIL"], 1), wrong)
        expect("a value too many", words(text, [("compare", dict(one, c="4"))]), (["FAIL"], 1), wrong)
        expect("no golden fails", words(None, [("compare", one)]), (["RECORDED"], 1), wrong)
        expect("no golden with --record", words(None, [("compare", one)], record=True), (["RECORDED"], 0), wrong)
        expect("no golden, two programs differ", words(None, [("compare", one), ("compare", two)], record=True),
               (["FAIL", "RECORDED"], 1), wrong)
        expect("the release answers the same", words(text, [("compare_release", one)]), (["ok"], 0), wrong)
        expect("the release differs", words(text, [("compare_release", two)]), (["FAIL"], 1), wrong)
        expect("the release differs as listed", words(text, [("compare_release", two)], "b\n"), (["ok"], 0), wrong)
        expect("a listed change did not happen", words(text, [("compare_release", one)], "b\n"), (["FAIL"], 1), wrong)
        for listed, problem, recording, wanted in ((True, "exit 1", False, (True, ["KNOWN"])),
                                                   (True, "", False, (True, ["FAIL"])),
                                                   (True, "", True, (False, ["FAIL"])),
                                                   (False, "exit 1", False, (False, []))):
            known = os.path.join(folder, "k.known-failure.txt")
            write_text(known, "a reason\n" if listed else "")
            checks = Checks(quiet=True)
            got = Goldens(folder, folder, checks, recording).is_known("k", "k", problem)
            expect(f"known failure: listed {listed}, problem {problem!r}, recording {recording}",
                   (got, [w for w, n in checks.names.items() if n]), wanted, wrong)
        expect("nothing checked", words(text, [], record=True), ([], 2), wrong)

        slow = [sys.executable, "-c", "import time; print('x', flush=True); time.sleep(60)"]
        started = time.monotonic()
        code, output = run(slow, 2)
        expect("a program that hangs is stopped", (code, output.strip(), time.monotonic() - started < 15),
               (None, "x", True), wrong)
        expect("an exit code", run([sys.executable, "-c", "raise SystemExit(7)"], 30)[0], 7, wrong)
        expect("a crash in words", ended(0xC0000005), "crashed, 0xc0000005", wrong)

        car = os.path.join(folder, "x.car")
        for data, wanted in ((b"rac\x01....main.lu", ["ok"]), (b"rac\x01", ["FAIL"]), (b"", ["FAIL"])):
            with open(car, "wb") as f:
                f.write(data)
            checks = Checks(quiet=True)
            check_car("car", car, checks)
            expect(f"resource.car {data!r}", [w for w, n in checks.names.items() if n], wanted, wrong)

    selftest_log(wrong)
    expect("every case file is there", [case for case, (path, _) in CASES.items() if not os.path.isfile(path)], [],
           wrong)
    cases = read_crypto_cases()
    expect("digest cases", (len(cases), len({name for _, name, _ in cases})), (539, 539), wrong)
    expect("lua table", lua_table({"b": 'x"\\y', "a": True}), 'return { a = true, b = "x\\"\\\\y" }\n', wrong)
    lines = "x\nPrepackage: running: \"java\" org.apache.tools.ant.launch.Launcher\nBuild: running: gradlew.bat\n"
    expect("the commands of a pack", len(tool_lines(lines)), 2, wrong)
    print(f"windows-check: selftest {'failed: ' + ', '.join(wrong) if wrong else 'passed'}")
    return 1 if wrong else 0


def selftest_log(wrong):
    """A recording printed into a job log comes back byte for byte; a log that lost or changed a line is refused."""
    def stamped(text, before=""):
        return "\ufeff" + "".join(f"{before}2026-12-31T10:00:{i % 60:02d}.1234567Z {line}\r\n"
                                   for i, line in enumerate(text.split("\n")))

    def back(text):
        try:
            return files_in_log(text)
        except CannotCheck as error:
            return str(error)

    with tempfile.TemporaryDirectory() as folder:
        printed = io.StringIO()
        with contextlib.redirect_stdout(printed):
            goldens = Goldens(os.path.join(folder, "none"), folder, Checks(), recording=True)
            goldens.compare("c", "p", {"a": "1", "b": "\u03b5\u03bb\u03bb\u03b7\u03bd\u03b9\u03ba\u03ac \u65e5\u672c",
                                       "c": "trailing  "})
            goldens.compare("d", "p", {"x": "y"})
            print_file("e.txt", "::error::x\n##[group]y\n\n|z|\n".encode())
        recorded = {}
        for name in os.listdir(os.path.join(folder, "golden")):
            with open(os.path.join(folder, "golden", name), "rb") as f:
                recorded[name] = f.read()
        recorded["e.txt"] = "::error::x\n##[group]y\n\n|z|\n".encode()
        log = "noise\n" + printed.getvalue() + "more noise"
        expect("a recording comes back from a stamped log", back(stamped(log)), recorded, wrong)
        expect("and from gh run view --log", back(stamped(log, "build\tCheck the libraries\t")), recorded, wrong)
        alone = log[log.index("windows-check: file: e.txt"):log.index("more noise")]
        expect("a log that starts with a file", back(stamped(alone)), {"e.txt": recorded["e.txt"]}, wrong)
        lines = log.split("\n")
        first = [i for i, line in enumerate(lines) if line.startswith("windows-check: file: ")][0]
        end = [i for i, line in enumerate(lines) if line.startswith("windows-check: file end: ")][0]
        last = [i for i, line in enumerate(lines) if line.startswith("windows-check: file end: ")][-1]

        def cut(index):
            return "\n".join(lines[:index] + lines[index + 1:])

        for what, text in (("one line cut", cut(first + 1)), ("its first line cut", cut(first)), ("its end cut", cut(end)),
                           ("a line changed", log.replace("trailing  ", "trailing ")),
                           ("a file printed twice", log + "\n" + log), ("no file", "noise\n"),
                           ("a name with a folder", log.replace("c.txt", "../c.txt"))):
            expect(f"from-log refuses: {what}", isinstance(back(stamped(text)), str), True, wrong)
        expect("from-log refuses: the log ends inside a file",
               isinstance(back(stamped("\n".join(lines[:last])).rstrip("\r\n")), str), True, wrong)

        def from_saved_log(text, golden):
            path = os.path.join(folder, "job.log")
            with open(path, "w", encoding="utf-8", newline="") as f:
                f.write(text)
            with contextlib.redirect_stdout(io.StringIO()):
                code = from_log(argparse.Namespace(log=path, golden=golden))
            back = {}
            for name in os.listdir(golden) if os.path.isdir(golden) else []:
                with open(os.path.join(golden, name), "rb") as f:
                    back[name] = f.read()
            return code, back

        expect("from-log writes the files", from_saved_log(stamped(log), os.path.join(folder, "back")), (0, recorded),
               wrong)
        expect("from-log writes nothing when its last file is cut",
               from_saved_log(stamped(cut(last - 1)), os.path.join(folder, "cut")), (1, {}), wrong)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)

    def mode(name, function, *options):
        sub = modes.add_parser(name)
        sub.set_defaults(function=function)
        for option in options:
            sub.add_argument(option, required=True)
        return sub

    mode("build-host", build_host, "--engine", "--host")
    sub = mode("libraries", libraries, "--engine", "--host", "--out")
    sub.add_argument("--release")
    sub.add_argument("--record", action="store_true")
    mode("assemble", assemble, "--engine", "--release", "--sdk")
    sub = mode("pack", pack, "--sdk", "--out", "--label")
    sub.add_argument("--android-sdk")
    sub.add_argument("--ant-launches", type=int, default=1)
    sub.add_argument("targets", nargs="+", choices=sorted(PACKS))
    sub = mode("simulator", simulator, "--sdk", "--mesa", "--out")
    sub.add_argument("--seconds", type=int, default=SIMULATOR_SECONDS)
    sub = mode("from-log", from_log)
    sub.add_argument("log")
    sub.add_argument("--golden", default=GOLDEN)
    mode("selftest", selftest)
    args = parser.parse_args()
    # A pipe on Windows takes the machine's code page, which cannot print every answer or a recorded file.
    sys.stdout.reconfigure(encoding="utf-8", errors="backslashreplace")
    sys.stderr.reconfigure(encoding="utf-8", errors="backslashreplace")
    if WINDOWS:
        # The programs started from here inherit it: a crash or a missing DLL ends them instead of opening a dialog.
        import ctypes
        ctypes.windll.kernel32.SetErrorMode(0x8003)
    try:
        return args.function(args)
    except CannotCheck as error:
        print(f"windows-check: cannot check: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
