#!/usr/bin/env python3
"""windows-check: run what the Windows solutions built, with no person and no display, and check the answers.

Modes:

    build-host --engine <tree> --host <dir>
                    compile the three small programs of host/ against the libraries the solutions left in the tree.
                    One program that does not build is one FAIL; the others are still made.
    libraries --engine <tree> --host <dir> --out <dir> [--release <sdk dir>] [--record] [--fips]
                    digests, LuaFileSystem, LuaSocket, SQLite and markdown, each in every program that carries it,
                    and that the build's LuaToCppFile.bat still refuses a broken Lua file. The built DLL, Simulator
                    and CoronaBuilder must name bcrypt.dll and hold no "CryptoPP", which the release's DLL holds.
                    --release   also run the programs of an installed release, and say what differs from the build.
                    --record    a check with no golden is RECORDED (written under <out>/golden), not failed.
                    --fips      the digests once more with Windows' FIPS policy on. It changes the machine's policy
                                for that time and puts back what was there; only the workflow's runner passes it.
                    Each RECORDED file is also printed into the log, between two marker lines:
                        windows-check: file: <name>: <n> lines, sha256 <hex>
                        |<line>|                (each line framed by |, so none starts with :: or ##[)
                        |hex <hex>|             (a line with what GitHub's log would mask as a password)
                        windows-check: file end: <name>
    from-log <log> [--golden <dir>]
                    write the files a saved job log prints, after checking each one's line count and SHA-256. It takes
                    GitHub's time stamps and a byte-order mark; one file that does not match its first line, or a cut
                    block, and nothing is written. --golden defaults to golden/ beside this script.
    assemble --engine <tree> --release <sdk dir> --sdk <dir>
                    an SDK folder as the installer lays it out: the release's files under the ones built here. Its
                    android-template.zip gets android/verification-metadata.xml and the sum of Gradle's distribution.
                    The release's files of Apache Ant are left out; the build must not bring them back.
    pack --sdk <dir> --out <dir> --label <word> [--android-sdk <dir>] [--ant-launches <n>] [--record] <target>...
                    package .github/smoke-build/project with that SDK's CoronaBuilder: win32, html5, android.
                    android: Gradle refuses every download that is not in the list or differs from it. What it fetched
                    is hashed; the files outside the list are PINS NEEDED and printed between two marker lines:
                        windows-check: pins: pins-needed.txt: <n> lines, sha256 <hex>
                        |<group>:<module>:<version> <file> <bytes> <sha256>|
                        windows-check: pins end: pins-needed.txt
                    The folder the packager leaves is compared with the template and the libraries of the SDK, and the
                    APK's list is printed between two such lines with the word "apk":
                        |<file> <bytes> <sha256>|
                    Then these are planted, and each must stop: a damaged template, no template, no libraries, one
                    wrong sum in the list, and the wrapper given a wrong sum. Last, a pack reaches the SDK through a
                    linked folder with a difficult name: only the folder it leaves is judged, not how Gradle ends.
                    --record    PINS NEEDED does not fail the run.
    simulator --sdk <dir> --mesa <x86 dir> --out <dir>
                    a try, not a check: start the Simulator on software OpenGL and see whether a project runs.
    selftest        plant wrong answers and see each one fail; needs no Windows.

Every line is `windows-check: <word>: <name>: <detail>`. The words: ok, FAIL, RECORDED (there was nothing to compare
with), KNOWN (fails, and golden/<case>.known-failure.txt says why), PINS NEEDED (Gradle fetched files outside the
list), UNTESTED (could not run here), info. RECORDED, KNOWN, PINS NEEDED and UNTESTED are never counted as ok, and the
last lines name each of them.

Exit: 0 every check passed; 1 a check failed, or was RECORDED or PINS NEEDED without --record; 2 cannot check; 3
(simulator only) the Simulator did not run a project.
"""

import argparse
import contextlib
import glob
import hashlib
import http.server
import importlib.util
import io
import itertools
import json
import os
import pathlib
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
from xml.etree import ElementTree

HERE = os.path.dirname(os.path.abspath(__file__))
GITHUB = os.path.dirname(HERE)
SUITE = os.path.join(GITHUB, "lua-api-suite")
SMOKE_BUILD = os.path.join(GITHUB, "scripts", "smoke-build.py")
SMOKE_PROJECT = os.path.join(GITHUB, "smoke-build", "project")
GOLDEN = os.path.join(HERE, "golden")
CRYPTO_CASES = os.path.join(HERE, "vectors", "crypto.txt")
DIGESTS = ("md4", "md5", "sha1", "sha224", "sha256", "sha384", "sha512")
WINDOWS = os.name == "nt"
CASE_SECONDS = 90
HOST_SECONDS = 90
# The limits of an Android run, java's 60 included, add up to 1125 s; the workflow's step has 1200.
PACK_SECONDS = {"win32": 150, "html5": 150, "android": 540}
PLANTED_STEP_SECONDS = 45  # three times
PLANTED_PACK_SECONDS = 150
PLANTED_WRAPPER_SECONDS = 60
LINKED_PACK_SECONDS = 180
SIMULATOR_SECONDS = 60
OUTPUT_TAIL_LINES = 40
CASE_RUNS = itertools.count(1)
NATIVE_DLL = "CoronaLabs.Corona.Native.dll"
# The built programs that compute digests: each must name Windows' bcrypt.dll and hold no CryptoPP.
DIGEST_PROGRAMS = (NATIVE_DLL, "Corona Simulator.exe", "CoronaBuilder.exe")
FIPS_KEY = r"SYSTEM\CurrentControlSet\Control\Lsa\FipsAlgorithmPolicy"
FIPS_ON = (1, 4)  # 4 is REG_DWORD
# A process reads the policy when it loads bcrypt.dll, so it is asked in a new one.
FIPS_MODE = ("import ctypes; on = ctypes.c_ubyte(); "
             "status = ctypes.windll.bcrypt.BCryptGetFipsAlgorithmMode(ctypes.byref(on)); print(status, on.value)")
PREFERENCES = r"Software\Ansca Corona\Corona Simulator\Preferences"
PINS = os.path.join(HERE, "android", "verification-metadata.xml")
PINS_XML = "{https://schema.gradle.org/dependency-verification}"
# The distribution the template's wrapper names, and its sum as gradle.org publishes it.
GRADLE_ZIP = "gradle-8.10.2-all.zip"
GRADLE_SHA256 = "2ab88d6de2c23e6adae7363ae6e29cbdd2a709e992929b48b6530fd0c7133bd6"
WRAPPER = "gradle/wrapper/gradle-wrapper.properties"
# What release 3740 carried to run Apache Ant.
ANT_FILES = ("Resources/ant.jar", "Resources/ant-launcher.jar", "Resources/AntInvoke.jar",
             "Resources/AntLiveManifest.jar", "Resources/build.xml", "APACHE LICENSE", "APACHE NOTICE")
TEST_JAR = "Resources/_coronatest.jar"
# The packager's two commands before Gradle.
UNPACKS = re.compile(r'7za\.exe" x -y ".*" -o"([^"]+)"$')
ZIPS = re.compile(r'7za\.exe" a -tzip "')
# Gradle writes the app's own over these two of the template's, in its manifest step.
GRADLE_WRITES = ("template/app/src/main/AndroidManifest.xml", "template/app/src/main/res/values/strings.xml")
# A space, a character of cmd, an accent, and a letter outside the Western code page.
LINK_NAME = "s & \u00e9 \u03bb"
# The settings script's own classpath: the first file Gradle checks.
PLANTED_PIN = ("com.beust", "klaxon", "5.5", "klaxon-5.5.jar")
REFUSED = re.compile(r"verification failed|failed verification|verification of gradle distribution failed", re.I)
LICENCE_ASKED = re.compile(r"licen[cs]es? have not been accepted|LicenceNotAccepted", re.I)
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
    # It needs only lfs. Both are asked for because only check-lua.exe has both: the release has another LuaFileSystem.
    "live-manifest": (os.path.join(OWN, "live-manifest.lua"), {"lfs", "socket"}),
    "suite-socket": (os.path.join(SUITE, "cases", "socket", "main.lua"), {"socket"}),
    "suite-library-finalizers": (os.path.join(SUITE, "cases", "library-finalizers", "main.lua"), {"socket", "lfs"}),
}
# GitHub's machines run on UTC, where some answers about local time look right when they are not. Windows' C library and
# the others read TZ when a program starts: EST5 is five hours behind UTC all year.
CASE_ENV = {"sqlite-answers": {"TZ": "EST5"}}


class CannotCheck(Exception):
    pass


class Checks:
    """Prints one line per check and counts them by word."""

    def __init__(self, quiet=False):
        self.names = {word: [] for word in ("ok", "FAIL", "RECORDED", "KNOWN", "PINS NEEDED", "UNTESTED")}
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
        for word in ("FAIL", "RECORDED", "KNOWN", "PINS NEEDED", "UNTESTED"):
            if self.names[word]:
                print(f"windows-check: {word}: {', '.join(self.names[word])}")
        if self.names["FAIL"] or ((self.names["RECORDED"] or self.names["PINS NEEDED"]) and not may_record):
            return 1
        if not self.names["ok"] and not self.names["RECORDED"] and not self.names["PINS NEEDED"]:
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
        --record a listed case that passes is recorded instead, so that its answers are there when the file goes."""
        known = self.known_failure(case)
        if not known:
            return False
        if problem:
            self.checks.say("KNOWN", name, f"{problem}; {known}")
            return True
        passed = f"passed, but {case}.known-failure.txt says it fails: delete the file"
        if self.recording:
            self.checks.say("info", name, passed)
            return False
        self.checks.record(name, False, passed)
        return True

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

    def changed_since_release(self, case):
        path = os.path.join(self.folder, f"{case}.changed-since-release.txt")
        return set(read_lines(path)) if os.path.isfile(path) else set()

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
        listed = self.changed_since_release(case)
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


# GitHub's log puts *** in place of what looks like a password, also in an answer about an address such as
# http://user:secret@example.com. A line with such a text is printed as "hex " and its bytes in hexadecimal.
MASKED = re.compile(r"password|passwd|secret|token|://[^/\s]*@|^hex ", re.I)


def log_line(line):
    return "hex " + line.encode("utf-8").hex() if MASKED.search(line) else line


def from_log_line(line):
    return bytes.fromhex(line[4:]).decode("utf-8") if re.fullmatch("hex (?:[0-9a-f]{2})+", line) else line


def print_file(name, data, word="file"):
    """Print a file, which ends with a line end, so that from-log can write it back byte for byte. from-log reads only
    the word "file"."""
    text = data.decode("utf-8")
    if text and not text.endswith("\n"):
        raise CannotCheck(f"{name} does not end with a line end")
    lines = text.split("\n")[:-1]
    sys.stdout.write(f"windows-check: {word}: {name}: {len(lines)} lines, sha256 {hashlib.sha256(data).hexdigest()}\n" +
                     "".join(f"|{log_line(line)}|\n" for line in lines) + f"windows-check: {word} end: {name}\n")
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
            lines.append(from_log_line(line[1:-1]))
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
    env = dict(os.environ, **program.get("env", {}), **CASE_ENV.get(case, {}))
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
                judge(program, case, goldens, checks,
                      lambda arguments: run_lua_case(program, case, work, port, arguments), plant)


def judge(program, case, goldens, checks, ask, plant=True):
    """Compare what ask(arguments) answers with the case's golden, and see that one planted wrong answer is noticed."""
    name = f"{case} in {program['name']}"
    values, problem, output = ask([])
    if goldens.is_known(case, name, problem):
        # The list only says that it fails: what it said this time has to be in the log.
        checks.tail(output)
        return
    if problem:
        checks.record(name, False, problem)
        checks.tail(output)
        return
    if program["release"]:
        goldens.compare_release(case, program["name"], values)
    else:
        goldens.compare(case, program["name"], values)
    if plant:
        planted, _, _ = ask(["plant=yes"])
        count = len(differences(values, planted))
        checks.record(f"{name}, planted wrong answer", count == 1, f"{count} of {len(values)} seen")


def across_versions(reference, values, listed):
    """(differences that fail, differences allowed): a reading may differ from the reference only in the listed names
    it asks for."""
    allowed = {name for name in listed if reference.get(name) != values.get(name)}

    def part(answers, inside):
        return {name: value for name, value in answers.items() if (name in allowed) == inside}

    as_listed = differences(part(reference, True), part(values, True))
    return differences(part(reference, False), part(values, False)), \
        [f"changed since the release, as listed: {line}" for line in as_listed]


def sqlite_programs(programs):
    return [p for p in programs if "lsqlite3" in p["has"] and not [n for n in p["needs"] if not os.path.exists(n)]]


def check_sqlite_exchange(programs, goldens, checks, work):
    """Each program writes a database, with and without a write-ahead log, and every other one reads it. The programs
    of the build must read the same; one of the release may differ from them only in the names of
    golden/sqlite.changed-since-release.txt."""
    listed = goldens.changed_since_release("sqlite")
    able = sqlite_programs(programs)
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
                wrong, as_listed = across_versions(reference, values, listed if reader["release"] else set())
                checks.record(f"{label}, read by {reader['name']}", not problem and not wrong, problem or
                              f"{len(values)} values" + (f", {len(as_listed)} as listed" if as_listed else ""))
                checks.tail("\n".join(wrong + as_listed) or (output if problem else ""))
            # A third reader that shares no code with the engine's copies.
            with contextlib.closing(sqlite3.connect(path)) as db:
                found = db.execute("PRAGMA integrity_check").fetchone()[0], \
                    db.execute("SELECT count(*) FROM kinds").fetchone()[0]
            checks.record(f"{label}, read by Python's SQLite {sqlite3.sqlite_version}", found == ("ok", 504), str(found))


def check_sqlite_saved(programs, goldens, checks, work):
    """The release writes the files that SQLite 3.55.0 reads in another way, and every program reads them: the build as
    golden/sqlite-saved.txt says, the release with the differences of its changed-since-release list."""
    able = sqlite_programs(programs)
    writer = next((p for p in able if p["release"]), None)
    if not writer:
        checks.say("UNTESTED", "sqlite-saved", "needs the release's program to write the files")
        return
    written = os.path.join(work, "saved")
    os.makedirs(written)
    _, problem, output = run_lua_case(writer, "sqlite", work, 0, [f"writeSaved={written}"])
    if problem:
        checks.record(f"sqlite-saved written by {writer['name']}", False, problem)
        checks.tail(output)
        return
    for reader in able:
        def ask(arguments):
            # A reading repairs the files, so each one gets its own copy.
            copy = os.path.join(work, f"saved{next(CASE_RUNS):04d}")
            shutil.copytree(written, copy)
            return run_lua_case(reader, "sqlite", work, 0, [f"readSaved={copy}", *arguments])

        judge(reader, "sqlite-saved", goldens, checks, ask)


# ---------------------------------------------------------------- the build's Lua to C++ script

# What the solutions compile their own Lua files with: a good file, and one it must refuse.
LUA_TO_CPP = {"good": ("return 1 + 1\n", True), "broken": ("return (1 +\n", False)}


def lua_to_cpp_result(compiles, code, made):
    """(whether LuaToCppFile.bat did what it must, in words): a good file gives exit 0 and its .cpp, a broken one
    another exit and no .cpp."""
    ok = (code == 0 and made) if compiles else (code not in (0, None) and not made)
    return ok, f"{ended(code)}, {'a' if made else 'no'} .cpp written"


def check_lua_to_cpp(engine, checks, work):
    tools = os.path.join(engine, "platform", "windows")
    for name, (text, compiles) in LUA_TO_CPP.items():
        folder = os.path.join(work, f"lua-to-cpp-{name}")
        source, target = os.path.join(folder, f"{name}.lua"), os.path.join(folder, "cpp")
        write_text(source, text)
        script = os.path.join(tools, "Build.Tools", "LuaToCppFile.bat")
        code, output = run(["cmd", "/d", "/c", script, os.path.join(tools, "Bin", "Lua"), os.path.join(folder, "obj"),
                            source, target], CASE_SECONDS)
        ok, detail = lua_to_cpp_result(compiles, code, os.path.isfile(os.path.join(target, f"{name}_luaload.cpp")))
        if not checks.record(f"LuaToCppFile.bat {'compiles a Lua file' if compiles else 'refuses a broken Lua file'}",
                             ok, detail):
            checks.tail(output)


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


def check_crypto(program, checks, label=""):
    if not os.path.isfile(program):
        checks.record(f"{label}digests", False, f"no {program}")
        return
    cases = read_crypto_cases()
    values, problem, output = run_crypto(program, cases)
    if problem:
        checks.record(f"{label}digests run", False, problem)
        checks.tail(output)
    for algorithm in DIGESTS:
        for kind, prefix in (("digest", f"{algorithm}."), ("hmac", f"hmac.{algorithm}.")):
            expected = {name: answer for _, name, answer in cases if name.startswith(prefix)}
            wrong = differences(expected, {name: values.get(name) for name in expected})
            checks.record(f"{label}{kind} {algorithm}", bool(expected) and not wrong,
                          f"{len(expected) - len(wrong)} of {len(expected)}")
            checks.tail("\n".join(wrong[:5]))
    # The same program, asked for something else: every answer must now be seen as wrong.
    changed = [(case + "00" if "*" not in case.rsplit("|", 1)[1] else case + "1", name, answer)
               for case, name, answer in cases]
    values, _, _ = run_crypto(program, changed)
    right = sum(values.get(name) == answer for _, name, answer in changed)
    checks.record(f"{label}digests, planted wrong data", len(values) == len(changed) and right == 0,
                  f"{right} of {len(changed)} passed by accident")


def fips_value():
    """(value, type) of the FIPS policy in the registry, or None when it has no value."""
    import winreg
    try:
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, FIPS_KEY) as key:
            return winreg.QueryValueEx(key, "Enabled")
    except FileNotFoundError:
        return None


def set_fips_value(value):
    """Write (value, type), or remove the value for None."""
    import winreg
    with winreg.CreateKeyEx(winreg.HKEY_LOCAL_MACHINE, FIPS_KEY, 0, winreg.KEY_SET_VALUE) as key:
        if value is None:
            with contextlib.suppress(FileNotFoundError):
                winreg.DeleteValue(key, "Enabled")
        else:
            winreg.SetValueEx(key, "Enabled", 0, value[1], value[0])


def fips_mode():
    """(whether Windows says the policy is on, in words), asked by a new process."""
    code, output = run([sys.executable, "-c", FIPS_MODE], CASE_SECONDS)
    status, _, on = output.strip().partition(" ")
    return code == 0 and status == "0" and on == "1", f"{ended(code)}, BCryptGetFipsAlgorithmMode: {output.strip()!r}"


def check_crypto_fips(program, checks):
    """The digests again, in a new process, with the FIPS policy on; the registry gets back what it had."""
    before = fips_value()
    try:
        set_fips_value(FIPS_ON)
        on, detail = fips_mode()
        if not on:
            checks.say("UNTESTED", "digests under the FIPS policy", f"the policy is not on: {detail}")
            return
        check_crypto(program, checks, "FIPS policy: ")
    finally:
        set_fips_value(before)


def crypto_library_words(built, sample):
    """[(word, name, detail)] for the search of Crypto++ in the built programs' bytes ({name: bytes, or None when the
    file is missing}) and in the release's DLL (bytes, or None with no release). A search that does not find it in the
    release's DLL proves nothing, so a program without it is then UNTESTED, never ok."""
    release = f"CryptoPP in the release's {NATIVE_DLL}"
    if sample is None:
        seen = ("UNTESTED", release, "no release here: nothing shows the search works")
    elif b"CryptoPP" in sample:
        seen = ("ok", release, "found: the search can see it")
    else:
        seen = ("UNTESTED", release, "not found there either: the search proves nothing")
    words = [seen]
    for name, data in built.items():
        line = f"no CryptoPP in {name}"
        if data is None:
            words.append(("FAIL", line, "not built"))
        elif b"CryptoPP" in data:
            words.append(("FAIL", line, "it still holds CryptoPP"))
        elif b"bcrypt.dll" not in data.lower():
            words.append(("FAIL", line, "it does not name bcrypt.dll"))
        else:
            words.append(("ok" if seen[0] == "ok" else "UNTESTED", line, "names bcrypt.dll"))
    return words


def check_crypto_library(engine, release, checks):
    def read(path):
        if not os.path.isfile(path):
            return None
        with open(path, "rb") as f:
            return f.read()

    corona = os.path.join(engine, "platform", "windows", "Bin", "Corona")
    built = {name: read(os.path.join(corona, name)) for name in DIGEST_PROGRAMS}
    sample = None
    if release:
        with zipfile.ZipFile(release_template(find_release(release))) as archive:
            sample = archive.read(NATIVE_DLL)
    for word, name, detail in crypto_library_words(built, sample):
        checks.say(word, name, detail)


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


def release_template(release):
    """The zip the release makes its Windows apps from: it keeps the DLL of an app."""
    return os.path.join(release, "Resources", "AppTemplates", "Win32", "Template.zip")


def release_programs(release, work):
    """The same for an installed release."""
    tools = os.path.join(release, "Native", "Corona", "win", "bin")
    lua, builder = os.path.join(tools, "lua.exe"), os.path.join(tools, "CoronaBuilder.exe")
    app = os.path.join(work, "release-app")
    with zipfile.ZipFile(release_template(release)) as archive:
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
        crypto = os.path.join(args.host, "check-crypto.exe")
        if not args.fips:
            checks.say("UNTESTED", "digests under the FIPS policy",
                       "not asked for: --fips changes the machine's policy")
        for name, check in (
                ("digests", lambda: check_crypto(crypto, checks)),
                *([("digests under the FIPS policy", lambda: check_crypto_fips(crypto, checks))] if args.fips else []),
                ("Crypto++ in the programs", lambda: check_crypto_library(os.path.abspath(args.engine), args.release,
                                                                         checks)),
                ("markdown", lambda: check_markdown(os.path.join(args.host, "check-markdown.exe"), checks, work)),
                ("Lua cases", lambda: check_lua_cases(programs, goldens, checks, work)),
                ("SQLite exchange", lambda: check_sqlite_exchange(programs, goldens, checks, work)),
                ("SQLite saved files", lambda: check_sqlite_saved(programs, goldens, checks, work)),
                ("exports", lambda: check_exports(
                    os.path.join(args.engine, "platform", "windows", "Bin", "Corona", NATIVE_DLL), goldens, checks)),
                ("LuaToCppFile.bat", lambda: check_lua_to_cpp(os.path.abspath(args.engine), checks, work))):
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
                            os.path.abspath(args.engine), host], HOST_SECONDS)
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
    checks = Checks()
    shutil.copytree(release, sdk)
    # The release's own copies would hide a build that still needs them.
    removed = files_there(sdk, ANT_FILES)
    for name in removed:
        os.remove(os.path.join(sdk, name))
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
    with open(PINS, "rb") as f:
        pins = f.read()
    url = pin_template(android_template(sdk), pins, GRADLE_SHA256)
    print(f"windows-check: info: assemble: android-template.zip pins {len(read_pins(pins))} files and {GRADLE_ZIP}; "
          f"its wrapper names {url}")
    brought = files_there(sdk, ANT_FILES)
    checks.record("assemble: no file of Apache Ant", not brought,
                  f"the build brings {', '.join(brought)}" if brought else f"{len(removed)} of the release removed")
    own = os.path.join(built, "Corona", TEST_JAR)
    checks.record(f"assemble: {TEST_JAR}", os.path.isfile(own) and same_file(own, os.path.join(sdk, TEST_JAR)),
                  "the build's own file")
    return checks.finish()


def files_there(folder, names):
    return [name for name in names if os.path.isfile(os.path.join(folder, name))]


def file_hash(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for part in iter(lambda: f.read(1 << 20), b""):
            digest.update(part)
    return digest.hexdigest()


def same_file(one, other):
    return os.path.isfile(other) and os.path.getsize(one) == os.path.getsize(other) and file_hash(one) == file_hash(other)


# ---------------------------------------------------------------- Android downloads, pinned

def android_template(sdk):
    return os.path.join(sdk, "Native", "Corona", "android", "resource", "android-template.zip")


def android_libraries(sdk):
    return os.path.join(sdk, "Native", "Corona", "android", "lib", "gradle")


def read_pins(data):
    """{(group, module, version, file): {sha256, ...}} of Gradle's verification file."""
    pins = {}
    for component in ElementTree.fromstring(data).iter(f"{PINS_XML}component"):
        module = (component.get("group"), component.get("name"), component.get("version"))
        for artifact in component.iter(f"{PINS_XML}artifact"):
            sums = pins.setdefault((*module, artifact.get("name")), set())
            for pin in artifact.iter(f"{PINS_XML}sha256"):
                sums.add(pin.get("value"))
                sums.update(trusted.get("value") for trusted in pin.iter(f"{PINS_XML}also-trust"))
    return pins


def template_root(archive):
    """The folder of the template inside its zip: where gradle/wrapper/ is."""
    wrappers = [name for name in archive.namelist() if name.replace("\\", "/").endswith(WRAPPER)]
    if len(wrappers) != 1:
        raise CannotCheck(f"{archive.filename} has {len(wrappers)} {WRAPPER}, not 1")
    return wrappers[0], wrappers[0][:-len(WRAPPER)]


def with_distribution_sum(properties, digest):
    lines = [line for line in properties.decode("utf-8").splitlines() if not line.startswith("distributionSha256Sum=")]
    return "".join(f"{line}\n" for line in lines + [f"distributionSha256Sum={digest}"]).encode("utf-8")


def pin_template(path, pins, digest):
    """Write the list as gradle/verification-metadata.xml of the template, and the distribution's sum into its wrapper's
    properties; return the address the wrapper names. Gradle then refuses what is not pinned, from the first run."""
    with zipfile.ZipFile(path) as archive:
        wrapper, root = template_root(archive)
        entries = [(info, archive.read(info)) for info in archive.infolist()]
    metadata = root + "gradle/verification-metadata.xml"
    url = ""
    with zipfile.ZipFile(path + ".new", "w", zipfile.ZIP_DEFLATED) as archive:
        for info, data in entries:
            if info.filename == wrapper:
                data = with_distribution_sum(data, digest)
                url = next((line.split("=", 1)[1] for line in data.decode("utf-8").splitlines()
                            if line.startswith("distributionUrl=")), "")
            if info.filename != metadata:
                archive.writestr(info, data)
        archive.writestr(metadata, pins)
    os.replace(path + ".new", path)
    return url.replace("\\:", ":")


def template_is_pinned(path, pins):
    """Whether the template carries this very list and the distribution's sum: without them Gradle checks nothing."""
    with zipfile.ZipFile(path) as archive:
        wrapper, root = template_root(archive)
        names = set(archive.namelist())
        metadata = root + "gradle/verification-metadata.xml"
        return (metadata in names and archive.read(metadata) == pins and
                f"distributionSha256Sum={GRADLE_SHA256}" in archive.read(wrapper).decode("utf-8").splitlines())


def planted_pins(pins, pin):
    """The list with one sum of one file changed."""
    group, module, version, name = pin
    text = pins.decode("utf-8")
    start = text.index(f'<component group="{group}" name="{module}" version="{version}">')
    start = text.index(f'<artifact name="{name}">', start)
    start = text.index('<sha256 value="', start) + len('<sha256 value="')
    wrong = "0" if text[start] != "0" else "1"
    return (text[:start] + wrong + text[start + 1:]).encode("utf-8")


def fetched_files(gradle_home):
    """[((group, module, version, file), path)] of what Gradle downloaded: its module cache, and the distributions its
    wrapper fetched, under the key ("gradle", "distribution", "", <zip name>)."""
    found = []
    cache = os.path.join(gradle_home, "caches", "modules-2", "files-2.1")
    for folder, _, names in os.walk(cache):
        # files-2.1/<group>/<module>/<version>/<sha1>/<file>
        parts = os.path.relpath(folder, cache).split(os.sep)
        for name in names:
            found.append(((*parts[:3], name) if len(parts) == 4 else ("?", "/".join(parts), "?", name),
                          os.path.join(folder, name)))
    for path in glob.glob(os.path.join(gradle_home, "wrapper", "dists", "*", "*", "*.zip")):
        found.append((("gradle", "distribution", "", os.path.basename(path)), path))
    return sorted(found)


def check_downloads(gradle_home, pins, checks, stopped):
    """Hash what Gradle fetched: a listed file that differs is a FAIL, one outside the list is printed and PINS NEEDED.
    Return whether any file was outside the list."""
    pins = {**pins, ("gradle", "distribution", "", GRADLE_ZIP): {GRADLE_SHA256}}
    outside, differ, size = [], 0, 0
    files = fetched_files(gradle_home)
    for key, path in files:
        name = f"{':'.join(key[:3])} {key[3]}"
        try:
            size += os.path.getsize(path)
            digest = file_hash(path)
        except OSError as error:
            checks.record(f"android download {name}", False, f"cannot be read: {error}")
            differ += 1
            continue
        if key not in pins:
            outside.append(f"{name} {os.path.getsize(path)} {digest}\n")
        elif digest not in pins[key]:
            checks.record(f"android download {name}", False,
                          f"sha256 {digest}, the list says {' or '.join(sorted(pins[key]))}")
            differ += 1
    checks.say("info", "android downloads", f"{len(files)} files, {size} bytes fetched by Gradle; "
                                            f"{len(outside)} outside the list, {differ} different from it")
    if outside:
        if not checks.quiet:
            print_file("pins-needed.txt", "".join(outside).encode("utf-8"), word="pins")
        checks.say("PINS NEEDED", "android downloads", f"{len(outside)} files outside the list. Gradle stops at the "
                   "first files it refuses, so files it asks for after them show only in a later run")
    elif stopped and not differ:
        checks.record("android downloads", False, "the pack stopped, and Gradle fetched no file that is outside the "
                      "list or differs from it")
    return bool(outside)


def refused(code, output, name):
    """Whether a program ended by itself with an error, said that verification failed, and named that file."""
    return code not in (0, None) and REFUSED.search(output) is not None and name in output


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
    done = subprocess.run(["cmd", "/d", "/c", "mklink", "/J", link, target], capture_output=True, text=True,
                          errors="replace")
    if done.returncode != 0:
        raise CannotCheck(f"cannot link {link}: {done.stderr.strip()}")


def pack_environment(sdk, work, android_sdk):
    """CoronaBuilder and the Android template find everything from CORONA_PATH, APPDATA and TEMP. TEMP is short: the
    web packager keeps its folder's path in 128 bytes."""
    env = dict(os.environ, CORONA_PATH=sdk + os.sep, APPDATA=os.path.join(work, "a"), TEMP=os.path.join(work, "t"))
    env["TMP"] = env["TEMP"]
    # What the packaging picks must come from the SDK folder, not from the machine.
    for name in ("JAVA_HOME", "ANDROID_HOME", "ANDROID_SDK_ROOT", "DEBUG_BUILD_PROCESS", "GRADLE_OPTS"):
        env.pop(name, None)
    os.makedirs(env["TEMP"])
    # A new folder, so that nothing the machine holds is used unchecked. Its properties win over the project's: the
    # list is strict, and the Android plugin installs no SDK package (those are not in the list).
    env["GRADLE_USER_HOME"] = os.path.join(work, "g")
    write_text(os.path.join(env["GRADLE_USER_HOME"], "gradle.properties"),
               "org.gradle.dependency.verification=strict\nandroid.builder.sdkDownload=false\n")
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
    builder = builder_of(sdk)
    out = os.path.abspath(args.out)
    # Not under the user's temporary folder: that path alone can be 40 characters.
    work = tempfile.mkdtemp(prefix="wc", dir=os.environ.get("SystemDrive", "C:") + os.sep)
    try:
        project = os.path.join(work, "project")
        shutil.copytree(SMOKE_PROJECT, project)
        env = pack_environment(sdk, work, args.android_sdk)
        for target in args.targets:
            guarded(f"{target} pack", lambda: pack_one(target, args, sdk, builder, project, work, out, env, checks), checks)
        if "android" in args.targets:
            for name, place, alter, message in STEP_PLANTS:
                guarded(f"android planted {name}", lambda: plant_step_failure(
                    name, place(sdk), alter, message, builder, project, work, out, args.label, env, checks), checks)
            guarded("android planted wrong sum",
                    lambda: plant_wrong_sum(sdk, builder, project, work, out, args.label, env, checks), checks)
            guarded("android planted wrapper", lambda: plant_wrapper(sdk, work, env, checks), checks)
            guarded("android linked folder",
                    lambda: pack_linked(sdk, project, work, out, args.label, env, checks), checks)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    return checks.finish(args.record)


def builder_of(sdk):
    return os.path.join(sdk, "Native", "Corona", "win", "bin", "CoronaBuilder.exe")


def build_app(target, name, builder, project, work, env, seconds, level="2"):
    """CoronaBuilder for one target, with folders of its own; return (exit code, output, what it made, seconds)."""
    destination, temp = os.path.join(work, "out", name), os.path.join(env["TEMP"], name)
    os.makedirs(destination)
    os.makedirs(temp)
    params = dict(PACKS[target]["params"], platform=target, appName="Smoke", appVersion="1.0", projectPath=project,
                  dstPath=destination)
    params_path = os.path.join(work, f"{name}.lua")
    write_text(params_path, lua_table(params))
    started = time.monotonic()
    # The Android packager's folder stays, to be compared; it goes with the work folder.
    keep = preference("retainBuildTmpDir", "1") if target == "android" else contextlib.nullcontext()
    with preference("debugBuildProcess", level), keep:
        code, output = run([builder, "build", "--lua", params_path], seconds, env=dict(env, TEMP=temp, TMP=temp),
                           cwd=work)
    # Built with a window, the packager writes Gradle's output to a file in its temporary folder instead.
    for log in glob.glob(os.path.join(temp, "*", "gradleLogFile.log")):
        with open(log, encoding="utf-8", errors="replace") as f:
            output += f.read()
    return code, output, os.path.join(destination, PACKS[target]["output"]), round(time.monotonic() - started)


def pack_one(target, args, sdk, builder, project, work, out, env, checks):
    if target == "android":
        with open(PINS, "rb") as f:
            pins = f.read()
        # Without them Gradle would fetch unchecked, so nothing is packed.
        if not checks.record("android-template.zip carries the list and the distribution's sum",
                             template_is_pinned(android_template(sdk), pins)):
            return
    code, output, made, seconds = build_app(target, target, builder, project, work, env, PACK_SECONDS[target])
    write_text(os.path.join(out, f"{args.label}-{target}.log"), output)
    if target == "android":
        # Before anything is cleaned up: what Gradle left is the only record of what it fetched.
        outside = check_downloads(env["GRADLE_USER_HOME"], read_pins(pins), checks, stopped=code != 0)
        if LICENCE_ASKED.search(output):
            checks.record("android licences", False, "Gradle asks for an Android SDK licence; this check accepts none")
        if outside and code == 0:
            checks.record("android pack", False, "Gradle used files outside the list without refusing them")
            return
        # Any other failure falls through to the FAIL below, whatever else is in the cache.
        if outside and code is not None and REFUSED.search(output):
            checks.say("PINS NEEDED", "android pack", f"stopped by Gradle at files outside the list, {seconds} s")
            checks.tail(output)
            return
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
        check_commands(lines, args.ant_launches, checks)
        check_step(sdk, lines, checks, "android step before Gradle")
        print_apk(f"{args.label}-android.files.txt", made, checks)


def check_commands(lines, ant_launches, checks):
    """What an Android pack ran. No Ant is also what a pack with no step at all shows, so the step's own two count."""
    for name, pattern, wanted in (("ant launches", r"org\.apache\.tools\.ant\.launch\.Launcher", ant_launches),
                                  ("template unpacked by 7za.exe", UNPACKS, 1), ("input.zip made by 7za.exe", ZIPS, 1),
                                  ("gradle launches", r"gradlew\.bat", 1)):
        count = sum(re.search(pattern, line) is not None for line in lines)
        checks.record(f"android {name}", count == wanted, f"{count}, expected {wanted}")


def check_step(sdk, lines, checks, name):
    """The folder the packager left, which the line that unpacks the template names, against the SDK."""
    folders = [found.group(1) for found in map(UNPACKS.search, lines) if found]
    if not checks.record(f"{name} names its folder", len(folders) == 1, ", ".join(folders) or "no folder in the log"):
        return
    wanted = step_files(sdk)
    problems = step_problems(wanted, folders[0])
    checks.record(name, not problems, f"{len(problems)} problems" if problems else
                  f"{len(wanted)} files of the template and the libraries are in the folder and in input.zip")
    checks.tail("\n".join(problems))


def step_files(sdk):
    """{name: sha256} of what the step must leave: the template's files, and over them the libraries'."""
    with zipfile.ZipFile(android_template(sdk)) as archive:
        wanted = {name.replace("\\", "/"): hashlib.sha256(archive.read(name)).hexdigest()
                  for name in archive.namelist() if not name.endswith(("/", "\\"))}
    wanted.update((f"template/app/libs/{name}", digest)
                  for name, digest in listed_files(android_libraries(sdk)).items())
    return wanted


def step_problems(wanted, folder):
    """What is not as the step must leave it. Gradle ran in the folder since, but input.zip is from before."""
    problems = [] if "template/app/libs/Corona.aar" in wanted else ["the SDK has no Corona.aar"]
    for name, digest in sorted(wanted.items()):
        path = os.path.join(folder, *name.split("/"))
        if not os.path.isfile(path):
            problems.append(f"{name}: not in the folder")
        elif name not in GRADLE_WRITES and file_hash(path) != digest:
            problems.append(f"{name}: differs in the folder")
    package = os.path.join(folder, "input.zip")
    if not os.path.isfile(package):
        return problems + ["no input.zip"]
    try:
        packed = {name.replace("\\", "/"): digest for name, digest in listed_files(package).items()}
    except zipfile.BadZipFile as error:
        return problems + [f"input.zip: {error}"]
    for name, digest in sorted(wanted.items()):
        if packed.get(name) != digest:
            problems.append(f"{name}: {'differs in' if name in packed else 'not in'} input.zip")
    if "resource.car" in packed:
        problems.append("resource.car: in input.zip")
    return problems


def print_apk(name, apk, checks):
    """The package's whole list into the log, so that two runs can be compared by their logs alone."""
    with zipfile.ZipFile(apk) as archive:
        lines = sorted(f"{entry.filename} {entry.file_size} {hashlib.sha256(archive.read(entry)).hexdigest()}\n"
                       for entry in archive.infolist())
    if not checks.quiet:
        print_file(name, "".join(lines).encode("utf-8"), word="apk")


def damage_zip(kept, path):
    """A copy with one byte changed in the middle of its largest file."""
    with zipfile.ZipFile(kept) as archive:
        entry = max(archive.infolist(), key=lambda entry: entry.compress_size)
    with open(kept, "rb") as f:
        data = bytearray(f.read())
    name_size, extra_size = struct.unpack_from("<HH", data, entry.header_offset + 26)
    data[entry.header_offset + 30 + name_size + extra_size + entry.compress_size // 2] ^= 0xFF
    with open(path, "wb") as f:
        f.write(data)


# What is taken from the SDK, what comes in its place, and what the packager must say with that path.
UNPACK_FAILED = "failed to unpack the Android template "
STEP_PLANTS = (
    ("damaged template", android_template, damage_zip, UNPACK_FAILED),
    ("missing template", android_template, None, UNPACK_FAILED),
    ("missing libraries", android_libraries, None, "failed to copy the Android libraries from "),
)


@contextlib.contextmanager
def set_aside(path, alter=None):
    """Take a file or folder away, let alter(kept, path) put another in its place, and put the first one back."""
    kept = path + ".kept"
    os.rename(path, kept)
    try:
        if alter:
            alter(kept, path)
        yield
    finally:
        if alter and os.path.exists(path):
            os.remove(path)
        os.rename(kept, path)


def stopped_by_step(code, output, made, message, path):
    """Whether a pack ended by itself with an error, before Gradle and with no APK, and named the path."""
    ending = "/".join(path.replace("\\", "/").split("/")[-5:])
    said = any(message in line and line.replace("\\", "/").rstrip().endswith("/" + ending)
               for line in output.splitlines())
    return (code not in (0, None) and not os.path.exists(made) and said
            and not any("gradlew.bat" in line for line in tool_lines(output)))


def plant_step_failure(name, path, alter, message, builder, project, work, out, label, env, checks):
    """A pack with a damaged SDK must stop before Gradle and say at which file or folder."""
    label_name = f"android-{name.replace(' ', '-')}"
    with set_aside(path, alter):
        code, output, made, seconds = build_app("android", label_name, builder, project, work, env,
                                                PLANTED_STEP_SECONDS)
    write_text(os.path.join(out, f"{label}-{label_name}.log"), output)
    if not checks.record(f"android stops before Gradle: {name}",
                         stopped_by_step(code, output, made, message, path), f"{ended(code)}, {seconds} s"):
        checks.tail(output)


def pack_linked(sdk, project, work, out, label, env, checks):
    """The pack once more with the SDK behind a link of a difficult name. Only the step before Gradle is judged: how
    Gradle copes with such a path is printed."""
    link = os.path.join(work, LINK_NAME)
    link_folder(link, sdk)
    try:
        code, output, made, seconds = build_app("android", "android-linked", builder_of(link), project, work,
                                                dict(env, CORONA_PATH=link + os.sep), LINKED_PACK_SECONDS)
    finally:
        os.rmdir(link)  # the link only
    write_text(os.path.join(out, f"{label}-android-linked.log"), output)
    lines = tool_lines(output)
    for line in lines:
        checks.say("info", "command", line)
    # The name's first part only: the log may hold its last letters in another encoding.
    checks.record("android linked folder is used",
                  any(UNPACKS.search(line) and LINK_NAME[:4] in line for line in lines))
    check_step(sdk, lines, checks, "android step with a linked folder")
    checks.say("info", "android pack with a linked folder, not judged",
               f"{ended(code)}, {seconds} s, {'an' if os.path.exists(made) else 'no'} APK")
    checks.tail(output)


def plant_wrong_sum(sdk, builder, project, work, out, label, env, checks):
    """The pack again, with one sum of the list changed: Gradle must stop and name that file. It reuses what the pack
    fetched. At this level the packager hides the output of 7za.exe, as it does by default, so Gradle only starts if the
    commands work that way too."""
    template = android_template(sdk)
    kept = template + ".kept"
    shutil.copy2(template, kept)
    try:
        with open(PINS, "rb") as f:
            pin_template(template, planted_pins(f.read(), PLANTED_PIN), GRADLE_SHA256)
        code, output, _, seconds = build_app("android", "android-planted", builder, project, work, env,
                                             PLANTED_PACK_SECONDS, level="1")
    finally:
        os.replace(kept, template)
    write_text(os.path.join(out, f"{label}-android-planted.log"), output)
    if not checks.record("android refuses a wrong sum in the list", refused(code, output, PLANTED_PIN[3]),
                         f"{ended(code)}, {seconds} s, {PLANTED_PIN[3]} planted"):
        checks.tail(output)


def plant_wrapper(sdk, work, env, checks):
    """The template's own wrapper, pointed at a small local zip with Gradle's sum, must refuse that zip."""
    folder, small = os.path.join(work, "wrapper"), os.path.join(work, "small.zip")
    with zipfile.ZipFile(android_template(sdk)) as archive:
        _, root = template_root(archive)
        for name in archive.namelist():
            inner = name[len(root):].replace("\\", "/")
            if name.startswith(root) and (inner == "gradlew.bat" or inner.startswith("gradle/wrapper/")) \
                    and not inner.endswith("/"):
                path = os.path.join(folder, *inner.split("/"))
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "wb") as f:
                    f.write(archive.read(name))
    with zipfile.ZipFile(small, "w") as archive:
        archive.writestr("small/bin/gradle", "not a distribution\n")
    properties = os.path.join(folder, *WRAPPER.split("/"))
    with open(properties, "rb") as f:
        lines = [line for line in f.read().decode("utf-8").splitlines() if not line.startswith("distributionUrl=")]
    lines.append("distributionUrl=" + pathlib.Path(small).as_uri().replace(":", "\\:"))
    with open(properties, "wb") as f:
        f.write(with_distribution_sum("".join(f"{line}\n" for line in lines).encode("utf-8"), GRADLE_SHA256))
    code, output = run(["cmd", "/d", "/c", os.path.join(folder, "gradlew.bat"), "--version"], PLANTED_WRAPPER_SECONDS,
                       env=dict(env, GRADLE_USER_HOME=os.path.join(work, "gw"), JAVA_HOME=os.path.join(sdk, "jre")),
                       cwd=folder)
    if not checks.record("android wrapper refuses a wrong sum", refused(code, output, "small.zip"), ended(code)):
        checks.tail(output)


# ---------------------------------------------------------------- the Simulator, a try

def windows_of(pid):
    """What a process's visible windows say, without a picture: per window its class, its title and the texts in it,
    and the handle of each text."""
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
            found[-1][0].append(text)
            found[-1][1][text] = window
        return True

    @callback
    def on_window(window, _):
        owner = wintypes.DWORD()
        user32.GetWindowThreadProcessId(window, ctypes.byref(owner))
        if owner.value == pid and user32.IsWindowVisible(window):
            kind = ctypes.create_unicode_buffer(256)
            user32.GetClassNameW(window, kind, 256)
            found.append(([kind.value, text_of(window)], {}))
            user32.EnumChildWindows(window, on_child, 0)
        return True

    user32.EnumWindows(on_window, 0)
    return found


def press(button):
    """Click a dialog's button: the message the button itself sends to its dialog."""
    import ctypes
    from ctypes import wintypes
    user32 = ctypes.WinDLL("user32")
    button = wintypes.HWND(button)
    user32.GetParent.restype = wintypes.HWND
    user32.PostMessageW(wintypes.HWND(user32.GetParent(button)), 0x0111, user32.GetDlgCtrlID(button), button)  # WM_COMMAND


def opengl_files(pid):
    """The OpenGL files a process has loaded: Mesa's beside the program, or the system's."""
    import ctypes
    from ctypes import wintypes
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.OpenProcess.restype = wintypes.HANDLE
    process = wintypes.HANDLE(kernel32.OpenProcess(0x0410, False, pid))  # to ask about it and to read its memory
    if not process.value:
        return [f"cannot be read: error {ctypes.get_last_error()}"]
    try:
        modules, needed, path = (wintypes.HMODULE * 1024)(), wintypes.DWORD(), ctypes.create_unicode_buffer(1024)
        # 3: the 32-bit files too, although this program is a 64-bit one.
        if not kernel32.K32EnumProcessModulesEx(process, modules, ctypes.sizeof(modules), ctypes.byref(needed), 3):
            return [f"cannot be read: error {ctypes.get_last_error()}"]
        names = []
        for module in modules[:needed.value // ctypes.sizeof(wintypes.HMODULE)]:
            if kernel32.K32GetModuleFileNameExW(process, wintypes.HMODULE(module), path, 1024):
                names.append(path.value)
        return [name for name in names if re.search(r"opengl|gallium|vulkan", os.path.basename(name), re.I)]
    finally:
        kernel32.CloseHandle(process)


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


IGNORE = "Ignore"


def video_warning(texts):
    """Whether a window is the Simulator's own warning about the video hardware, which offers to go on."""
    return texts[0] == "#32770" and IGNORE in texts and any("minimum supported video hardware" in text for text in texts)


# The try's project: it asks the Simulator's own copies of the libraries, covers the screen with one colour, lets three
# frames pass, reads a pixel back and exits 7. display.colorSample draws the scene again, into a texture of its own, and
# calls its listener before it returns. So the right colour shows that the engine draws with this OpenGL and reads it
# back, not that the window showed it.
# A preference read back at once comes from memory: the engine reads its database again only when the file's time
# changed, so the project changes it before it reads.
SIMULATOR_PROJECT = """
print("simulator-try: " .. system.getInfo("platform") .. " " .. system.getInfo("build"))
print("simulator-try: renderer " .. tostring(system.getInfo("GL_RENDERER")))
local function ask(name, question)
	local ok, answer = pcall(question)
	print("simulator-try: " .. name .. " " .. (ok and tostring(answer) or "error: " .. tostring(answer)))
end
ask("digests", function()
	local crypto, answers = require("crypto"), {}
	for _, name in ipairs({ "md4", "md5", "sha1", "sha224", "sha256", "sha384", "sha512" }) do
		answers[#answers + 1] = name .. "=" .. crypto.digest(crypto[name], "The quick brown fox jumps over the lazy dog")
	end
	return table.concat(answers, ",")
end)
ask("sqlite3", function()
	local sqlite3 = require("sqlite3")
	local path = system.pathForFile("simulator-try.db", system.DocumentsDirectory)
	os.remove(path)
	local db = assert(sqlite3.open(path))
	assert(db:exec("CREATE TABLE t (value REAL); INSERT INTO t VALUES (1.23*2.34)") == sqlite3.OK, db:errmsg())
	db:close()
	db = assert(sqlite3.open(path))
	local text
	for value in db:urows("SELECT CAST(value AS TEXT) FROM t") do
		text = value
	end
	db:close()
	return tostring(text) .. " " .. sqlite3.version()
end)
ask("preference", function()
	assert(system.setPreferences("app", { simulatorTry = 1.23 * 2.34 }))
	local sandbox = assert(system.pathForFile("x", system.DocumentsDirectory):match("^(.*[/\\\\])Documents[/\\\\]x$"))
	assert(require("lfs").touch(sandbox .. ".system\\\\CoronaPreferences.sqlite", 1000000000, 1000000000))
	return system.getPreference("app", "simulatorTry", "string")
end)
local x, y = display.contentCenterX, display.contentCenterY
display.newRect(x, y, 2 * display.actualContentWidth, 2 * display.actualContentHeight):setFillColor(0.2, 0.6, 0.4)
local frames = 0
Runtime:addEventListener("enterFrame", function()
	frames = frames + 1
	if frames == 1 then
		print("simulator-try: frame")
	elseif frames == 4 then
		display.colorSample(x, y, function(event)
			print(("simulator-try: pixel %.2f %.2f %.2f"):format(event.r, event.g, event.b))
		end)
		os.exit(7)
	end
end)
"""
SIMULATOR_PIXEL = (0.2, 0.6, 0.4)
DIGEST_TEXT = "The quick brown fox jumps over the lazy dog"
# SQLite's text for 1.23*2.34: the engine keeps 15 digits, where 17 would give 2.8781999999999997.
DECIMAL_TEXT = "%.15g" % (1.23 * 2.34)
SANDBOX = re.compile(r"^\s*Project sandbox folder: .*\\project-([0-9A-Fa-f]{32})\\Documents\s*$", re.M)


def simulator_result(code, output):
    """(whether a project ran and drew, in words). Only the colour read back shows that the engine drew: a frame event
    comes before the drawing of its frame."""
    renderer = re.search(r"^simulator-try: renderer (.*)$", output, re.M)
    renderer = renderer.group(1).strip() if renderer else ""
    frame = "simulator-try: frame" in output
    pixel = re.search(r"^simulator-try: pixel ([0-9.]+) ([0-9.]+) ([0-9.]+)\s*$", output, re.M)
    right = bool(pixel) and all(abs(float(got) - wanted) < 0.02 for got, wanted in zip(pixel.groups(), SIMULATOR_PIXEL))
    # "GDI Generic" is Windows' own OpenGL 1.1, which cannot draw what the engine asks for.
    has_renderer = renderer not in ("", "nil", "GDI Generic")
    return code == 7 and right and has_renderer, f"{ended(code)}; " + (
        "the project printed nothing" if "simulator-try:" not in output else
        "the project printed but ran no frame" if not frame else
        "it ran frames, but OpenGL has no renderer for them" if not has_renderer else
        f"it ran frames with {renderer}, but no colour was read back" if not pixel else
        f"it drew the project's colour with {renderer}" if right else
        f"it ran frames with {renderer}, but the colour read back is {' '.join(pixel.groups())}")


def simulator_wanted(project):
    """What the Simulator's own copies of the libraries must answer: the sandbox folder is named by the MD5 of the
    project's path in lower case, and the digests are those of the digest cases of the same text."""
    data = DIGEST_TEXT.encode("utf-8").hex()
    digests = {case.split("|")[2]: answer for case, _, answer in read_crypto_cases()
               if case.split("|")[1] == "digest" and case.split("|")[4] == data}
    return {"sandbox": hashlib.md5(project.lower().encode("utf-8")).hexdigest().upper(),
            "digests": ",".join(f"{name}={digests.get(name)}" for name in DIGESTS),
            "sqlite3": DECIMAL_TEXT, "preference": DECIMAL_TEXT}


def simulator_libraries(output, project):
    """(right, wrong or not asked, in words). The first word of each answer is compared; the rest is said with it."""
    got = dict(re.findall(r"^simulator-try: (digests|sqlite3|preference) (.*?)\s*$", output, re.M))
    sandbox = SANDBOX.search(output)
    if sandbox:
        got["sandbox"] = sandbox.group(1).upper()
    if not got:
        return "not asked", "the Simulator printed no sandbox folder and the project no answer"
    wanted = simulator_wanted(project)
    wrong = [f"{name}: expected {value!r}, got {got.get(name)!r}" for name, value in wanted.items()
             if (got.get(name) or "").split(" ")[0] != value]
    if wrong:
        return "wrong", "; ".join(wrong)
    return "right", "; ".join(f"{name} {got[name]}" for name in wanted if name != "digests") + ", seven digests"


def simulator_libraries_line(output, project):
    """A try too, said after worked=: a wrong answer warns, and does not change whether the Simulator ran a project."""
    try:
        word, detail = simulator_libraries(output, project)
    except Exception as error:  # noqa: BLE001 - answers that cannot be judged count as wrong
        word, detail = "wrong", f"cannot be judged: {type(error).__name__}: {error}"
    print(f"windows-check: the Simulator's libraries: {word}: {detail}")
    if word == "wrong":
        print(f"::warning title=The Simulator's libraries::{detail}")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f:
            f.write(f"The Simulator's libraries: {word} ({detail})\n")


def simulator(args):
    """Copy the SDK, put Mesa's two DLLs beside the Simulator, start a project that draws, reads a pixel back and
    exits 7. The warning about the video hardware is answered as a user can: Ignore."""
    sdk, out = find_release(args.sdk), os.path.abspath(args.out)
    os.makedirs(out, exist_ok=True)
    seen, facts, pressed = [], [], []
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
        write_text(os.path.join(project, "main.lua"), SIMULATOR_PROJECT)
        env = dict(os.environ, GALLIUM_DRIVER="llvmpipe", LIBGL_ALWAYS_SOFTWARE="1", CORONA_PATH=copy + os.sep)
        started = time.monotonic()

        def look(process):
            after = f"after {time.monotonic() - started:.0f} s"
            for window, handles in windows_of(process.pid):
                if window not in seen:
                    seen.append(window)
                    print(f"windows-check: info: window {after}: {window}", flush=True)
                    print(f"windows-check: info: OpenGL files loaded: {opengl_files(process.pid)}", flush=True)
                if video_warning(window) and not pressed:
                    pressed.append(IGNORE)
                    press(handles[IGNORE])
                    print(f"windows-check: info: pressed {IGNORE} {after}", flush=True)
            if len(facts) < 3 and time.monotonic() - started > (5, 20, SIMULATOR_SECONDS - 5)[len(facts)]:
                facts.append(os.path.join(out, f"screen-{len(facts) + 1}.png"))
                take_screenshot(facts[-1], work)

        def watch(process):
            # An error in looking must not end the try: the program would stay behind and its output would be lost.
            try:
                look(process)
            except Exception as error:  # noqa: BLE001
                print(f"windows-check: info: the windows cannot be read: {type(error).__name__}: {error}", flush=True)

        # 0 there means "the last run crashed" and opens a dialog; a run ended by os.exit leaves 0 behind.
        with preference("lastRunSucceeded", 1), preference("ShowRuntimeErrors", 0):
            code, output = run([os.path.join(copy, "Corona Simulator.exe"), "-no-console", "-allowLuaExit", project],
                               args.seconds, env=env, cwd=copy, on_wait=watch)
    write_text(os.path.join(out, "simulator.log"), output)
    print("\n".join(f"    {line}" for line in output.splitlines()[-OUTPUT_TAIL_LINES:]))
    worked, reason = simulator_result(code, output)
    if pressed:
        reason += "; its warning about the video hardware was ignored"
    if seen and not worked:
        reason += f"; windows seen: {[window[:3] for window in seen]}"
    print(f"windows-check: {'the Simulator ran a project' if worked else 'UNTESTED: the Simulator did not run'}: {reason}")
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as f:
            f.write(f"worked={'yes' if worked else 'no'}\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f:
            f.write(f"Simulator on software OpenGL: {'ran a project' if worked else '**did not run**, so nothing that needs it was tested'} ({reason})\n")
    simulator_libraries_line(output, project)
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
                                                   (True, "", True, (False, [])),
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
    selftest_pins(wrong)
    selftest_pack(wrong)
    selftest_step(wrong)
    selftest_android_packs(wrong)
    selftest_assemble(wrong)
    selftest_simulator(wrong)
    selftest_exchange(wrong)
    selftest_saved(wrong)
    selftest_everyday(wrong)
    selftest_fips(wrong)
    selftest_crypto_library(wrong)
    for compiles, code, made, wanted in ((True, 0, True, True), (True, 1, False, False), (True, 0, False, False),
                                         (False, 1, False, True), (False, 0, True, False), (False, 1, True, False),
                                         (False, 0, False, False), (False, None, False, False)):
        expect(f"LuaToCppFile.bat, {'good' if compiles else 'broken'} file: {ended(code)}, .cpp {made}",
               lua_to_cpp_result(compiles, code, made)[0], wanted, wrong)
    expect("every case file is there", [case for case, (path, _) in CASES.items() if not os.path.isfile(path)], [],
           wrong)
    cases = read_crypto_cases()
    expect("digest cases", (len(cases), len({name for _, name, _ in cases})), (539, 539), wrong)
    expect("lua table", lua_table({"b": 'x"\\y', "a": True}), 'return { a = true, b = "x\\"\\\\y" }\n', wrong)
    lines = "x\nPrepackage: running: \"C:\\7za.exe\" x\nBuild: running: gradlew.bat\n"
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
            goldens.compare("d", "p", {"x": "y", "url.build": "http://user:secret@example.com:8080/a",
                                       "url.parse.password": "secret"})
            print_file("e.txt", "::error::x\n##[group]y\n\n|z|\nhex 61\nhex x\n".encode())
        recorded = {}
        for name in os.listdir(os.path.join(folder, "golden")):
            with open(os.path.join(folder, "golden", name), "rb") as f:
                recorded[name] = f.read()
        recorded["e.txt"] = "::error::x\n##[group]y\n\n|z|\nhex 61\nhex x\n".encode()
        log = "noise\n" + printed.getvalue() + "more noise"
        expect("no line of a recording looks like a password",
               [line for line in log.split("\n") if "secret" in line or "password" in line], [], wrong)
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


def selftest_pins(wrong):
    """The list as Gradle reads it, a template given it, and what a made-up Gradle cache folder holds."""
    with open(PINS, "rb") as f:
        pins = f.read()
    listed = read_pins(pins)
    expect("the list: files, and the planted one is in it", (len(listed), PLANTED_PIN in listed), (409, True), wrong)
    planted = read_pins(planted_pins(pins, PLANTED_PIN))
    expect("one planted sum", [key for key in listed if listed[key] != planted[key]], [PLANTED_PIN], wrong)

    with tempfile.TemporaryDirectory() as folder:
        template = os.path.join(folder, "android-template.zip")
        with zipfile.ZipFile(template, "w") as archive:
            archive.writestr("template/gradlew.bat", "@rem\r\n")
            archive.writestr("template/" + WRAPPER, "distributionUrl=https\\://services.gradle.org/distributions/"
                             f"{GRADLE_ZIP}\ndistributionSha256Sum={'1' * 64}\nzipStorePath=wrapper/dists\n")
            archive.writestr("template/app/x.txt", "x\n")
        expect("a template without the list", template_is_pinned(template, pins), False, wrong)
        url = pin_template(template, pins, GRADLE_SHA256)
        with zipfile.ZipFile(template) as archive:
            properties = archive.read("template/" + WRAPPER).decode("utf-8")
            got = (url, template_is_pinned(template, pins), properties.count("distributionSha256Sum="),
                   archive.read("template/app/x.txt"), sorted(archive.namelist()))
        expect("a template given the list", got,
               (f"https://services.gradle.org/distributions/{GRADLE_ZIP}", True, 1, b"x\n",
                ["template/app/x.txt", "template/gradle/verification-metadata.xml", "template/" + WRAPPER,
                 "template/gradlew.bat"]), wrong)
        pin_template(template, planted_pins(pins, PLANTED_PIN), GRADLE_SHA256)
        expect("a template given another list", template_is_pinned(template, pins), False, wrong)
        with zipfile.ZipFile(template, "w") as archive:
            archive.writestr("template/app/x.txt", "x\n")
        try:
            pin_template(template, pins, GRADLE_SHA256)
            got = "pinned"
        except CannotCheck:
            got = "refused"
        expect("a template with no wrapper", got, "refused", wrong)

        known, new = b"known\n", b"new\n"
        own = (f'<verification-metadata xmlns="{PINS_XML[1:-1]}"><components>'
               f'<component group="g.h" name="m" version="1"><artifact name="m-1.jar">'
               f'<sha256 value="{hashlib.sha256(known).hexdigest()}"/></artifact></component>'
               '</components></verification-metadata>').encode("utf-8")

        def cache(files, record=False, stopped=True):
            """Words, exit and output of check_downloads over a Gradle home that holds {key: data}."""
            home = os.path.join(folder, "g")
            shutil.rmtree(home, ignore_errors=True)
            for (group, module, version, name), data in files.items():
                path = (os.path.join(home, "wrapper", "dists", "gradle-8.10.2-all", "abc", name) if group == "gradle"
                        else os.path.join(home, "caches", "modules-2", "files-2.1", group, module, version, "0f", name))
                os.makedirs(os.path.dirname(path), exist_ok=True)
                with open(path, "wb") as f:
                    f.write(data)
            checks, printed = Checks(), io.StringIO()
            with contextlib.redirect_stdout(printed):
                checks.say("ok", "something else")
                check_downloads(home, read_pins(own), checks, stopped)
                code = checks.finish(record)
            return {word: names for word, names in checks.names.items() if names and word != "ok"}, code, \
                printed.getvalue()

        listed_file, new_file = ("g.h", "m", "1", "m-1.jar"), ("g.h", "m", "1", "m-1-windows.jar")
        expect("downloads: every file listed and equal", cache({listed_file: known}, stopped=False)[:2], ({}, 0), wrong)
        expect("downloads: a listed file that differs", cache({listed_file: new})[:2],
               ({"FAIL": ["android download g.h:m:1 m-1.jar"]}, 1), wrong)
        expect("downloads: the distribution differs", cache({("gradle", "", "", GRADLE_ZIP): new})[:2],
               ({"FAIL": [f"android download gradle:distribution: {GRADLE_ZIP}"]}, 1), wrong)
        words, code, printed = cache({listed_file: known, new_file: new})
        expect("downloads: a new file fails", (words, code), ({"PINS NEEDED": ["android downloads"]}, 1), wrong)
        line = f"g.h:m:1 m-1-windows.jar 4 {hashlib.sha256(new).hexdigest()}\n"
        expect("downloads: a new file is printed", printed.count(
            f"windows-check: pins: pins-needed.txt: 1 lines, sha256 {hashlib.sha256(line.encode()).hexdigest()}\n"
            f"|{line[:-1]}|\nwindows-check: pins end: pins-needed.txt\n"), 1, wrong)
        expect("downloads: from-log leaves the printed pins alone",
               files_in_log(printed + "windows-check: file: a.txt: 1 lines, sha256 " +
                            hashlib.sha256(b"a\n").hexdigest() + "\n|a|\nwindows-check: file end: a.txt\n"),
               {"a.txt": b"a\n"}, wrong)
        expect("downloads: a new file with --record", cache({listed_file: known, new_file: new}, record=True)[:2],
               ({"PINS NEEDED": ["android downloads"]}, 0), wrong)
        expect("downloads: a stop that shows neither", cache({listed_file: known})[:2],
               ({"FAIL": ["android downloads"]}, 1), wrong)
        loop = os.path.join(folder, "g", "caches", "modules-2", "files-2.1", "g.h", "m", "1", "0f", "m-1-loop.jar")
        try:
            os.symlink(loop, loop)
        except (OSError, NotImplementedError):
            loop = None  # Windows without the right to make links: nothing to show here
        if loop:
            checks = Checks(quiet=True)
            check_downloads(os.path.join(folder, "g"), read_pins(own), checks, False)
            expect("downloads: a file that cannot be read fails and is named",
                   checks.names["FAIL"], ["android download g.h:m:1 m-1-loop.jar"], wrong)

    refusal = ("Dependency verification failed for configuration ':classpath'\n"
               "One artifact failed verification: klaxon-5.5.jar (com.beust:klaxon:5.5) from repository MavenRepo\n")
    other = refusal.replace("klaxon-5.5.jar", "gradle-8.8.0.jar")
    for code, output, name, wanted in ((1, refusal, PLANTED_PIN[3], True), (0, refusal, PLANTED_PIN[3], False),
                                       (None, refusal, PLANTED_PIN[3], False), (1, other, PLANTED_PIN[3], False),
                                       (1, "klaxon-5.5.jar\nBUILD FAILED\n", PLANTED_PIN[3], False),
                                       (1, "Verification of Gradle distribution failed!\n"
                                           " Distribution Url: file:/C:/wc/small.zip\n", "small.zip", True),
                                       (1, "Could not install Gradle distribution from 'file:/C:/wc/small.zip'.\n",
                                        "small.zip", False)):
        expect(f"refused: exit {code}, {output.splitlines()[0][:40]!r}", refused(code, output, name), wanted, wrong)


def selftest_simulator(wrong):
    """What a try is called, and which window is answered."""
    line, frame = "simulator-try: renderer llvmpipe (LLVM)\n", "simulator-try: frame\n"
    pixel, black = "simulator-try: pixel 0.20 0.60 0.40\n", "simulator-try: pixel 0.00 0.00 0.00\n"
    for what, code, output, wanted in (
            ("drew", 7, line + frame + pixel, (True, "exit 7; it drew the project's colour with llvmpipe (LLVM)")),
            ("drew nothing", 7, line + frame, (False, "exit 7; it ran frames with llvmpipe (LLVM), but no colour was read back")),
            ("drew black", 7, line + frame + black,
             (False, "exit 7; it ran frames with llvmpipe (LLVM), but the colour read back is 0.00 0.00 0.00")),
            ("drew nowhere", 7, "simulator-try: renderer \n" + frame + pixel, (False, "exit 7; it ran frames, but OpenGL has no renderer for them")),
            ("drew nowhere, nil", 7, "simulator-try: renderer nil\n" + frame + pixel,
             (False, "exit 7; it ran frames, but OpenGL has no renderer for them")),
            ("drew with Windows' own", 7, "simulator-try: renderer GDI Generic\n" + frame + pixel,
             (False, "exit 7; it ran frames, but OpenGL has no renderer for them")),
            ("no frame", 7, line, (False, "exit 7; the project printed but ran no frame")),
            ("another exit", 0, line + frame + pixel, (False, "exit 0; it drew the project's colour with llvmpipe (LLVM)")),
            ("nothing", 1, "", (False, "exit 1; the project printed nothing"))):
        expect(f"Simulator: {what}", simulator_result(code, output), wanted, wrong)
    warning = "WARNING: This machine does not meet the Solar2D Simulator's minimum supported video hardware requirements"
    for what, texts, wanted in (("the warning", ["#32770", "Warning", "Cancel", warning, IGNORE], True),
                                ("another dialog", ["#32770", "Error", "Abort", IGNORE], False),
                                ("no such button", ["#32770", "Warning", "OK", warning], False),
                                ("the main window", ["Afx:1", "Simulator", warning, IGNORE], False)):
        expect(f"Simulator: {what} is answered: {wanted}", video_warning(texts), wanted, wrong)

    # The sandbox folder of a run on GitHub, and the project's path in that run.
    project = r"C:\Users\runneradmin\AppData\Local\Temp\wchobygo_e\project"
    wanted = simulator_wanted(project)
    expect("Simulator's libraries: the sandbox folder of a run", wanted["sandbox"], "86198F456C7010AB593E8A2D56FA9AE6",
           wrong)
    expect("Simulator's libraries: seven digests of the text, from the digest cases",
           (wanted["digests"].count("="), "None" in wanted["digests"], f'"{DIGEST_TEXT}"' in SIMULATOR_PROJECT),
           (7, False, True), wrong)
    sandbox = ("Project sandbox folder: C:\\Users\\runneradmin\\AppData\\Local\\Corona Labs\\Corona Simulator\\"
               f"Sandbox\\project-{wanted['sandbox']}\\Documents\r\n")
    answers = (f"simulator-try: digests {wanted['digests']}\r\nsimulator-try: sqlite3 2.8782 3.19.3\r\n"
               "simulator-try: preference 2.8782\r\n")
    for what, output, word in (
            ("right", sandbox + answers, ("right", "sandbox 86198F456C7010AB593E8A2D56FA9AE6; sqlite3 2.8782 3.19.3; "
                                         "preference 2.8782, seven digests")),
            ("wrong", sandbox + answers.replace("sqlite3 2.8782", "sqlite3 2.8781999999999997"),
             ("wrong", "sqlite3: expected '2.8782', got '2.8781999999999997 3.19.3'")),
            ("another sandbox folder", sandbox.replace("project-8", "project-9") + answers,
             ("wrong", "sandbox: expected '86198F456C7010AB593E8A2D56FA9AE6', got '96198F456C7010AB593E8A2D56FA9AE6'")),
            ("an error", sandbox + answers.replace("preference 2.8782", "preference error: main.lua:9: x"),
             ("wrong", "preference: expected '2.8782', got 'error: main.lua:9: x'")),
            ("one missing", sandbox + answers.replace("simulator-try: digests", "digests"),
             ("wrong", f"digests: expected {wanted['digests']!r}, got None")),
            ("missing", "simulator-try: frame\n",
             ("not asked", "the Simulator printed no sandbox folder and the project no answer"))):
        expect(f"Simulator's libraries: {what}", simulator_libraries(output, project), word, wrong)
    summary = os.environ.pop("GITHUB_STEP_SUMMARY", None)
    try:
        for what, output, warned in (("right", sandbox + answers, False), ("wrong", sandbox, True),
                                     ("not judged", None, True)):
            printed = io.StringIO()
            with contextlib.redirect_stdout(printed):
                simulator_libraries_line(output, project)
            expect(f"Simulator's libraries, {what}: a warning", printed.getvalue().count("::warning"), int(warned),
                   wrong)
    finally:
        if summary is not None:
            os.environ["GITHUB_STEP_SUMMARY"] = summary


def selftest_exchange(wrong):
    """Databases read across versions, with stand-ins for the programs: which readers fail."""
    kept = run_lua_case
    built = {"content.real": "2.8782", "content.text": "x", "read.close": "true"}
    real, text = dict(built, **{"content.real": "2.8781999999999997"}), dict(built, **{"content.text": "y"})

    def stand_in(answers):
        def run_case(program, case, work, port, arguments=()):
            kind, _, path = arguments[0].partition("=")
            if kind == "read":
                return answers.get(program["name"], built), "", ""
            with contextlib.closing(sqlite3.connect(path)) as db:
                db.execute("CREATE TABLE kinds (n)")
                db.executemany("INSERT INTO kinds VALUES (?)", [(n,) for n in range(504)])
                db.commit()
            return {"write.close": "true"}, "", ""
        return run_case

    def failed(answers, listed=None):
        """(readings that passed, the readers of those that failed)."""
        with tempfile.TemporaryDirectory() as folder:
            if listed is not None:
                with open(os.path.join(folder, "sqlite.changed-since-release.txt"), "w", newline="") as f:
                    f.write(listed)
            checks = Checks(quiet=True)
            programs = [program(name, [], "built-in", {"lsqlite3"}, [], is_release=name == "release")
                        for name in ("build", "other build", "release")]
            globals()["run_lua_case"] = stand_in(answers)
            try:
                check_sqlite_exchange(programs, Goldens(folder, folder, checks), checks, folder)
            finally:
                globals()["run_lua_case"] = kept
            return len(checks.names["ok"]), sorted({name.rpartition("read by ")[2] for name in checks.names["FAIL"]})

    listed = "content.real\nversion\n"
    # 3 writers, 2 logs: 6 databases, each read by 3 programs and by Python.
    for what, answers, listing, wanted in (
            ("all read the same, no list", {}, None, (24, [])),
            ("the release differs as listed", {"release": real}, listed, (24, [])),
            ("the release differs, no list", {"release": real}, None, (18, ["release"])),
            ("the release differs outside the list", {"release": text}, listed, (18, ["release"])),
            ("the release differs in and outside the list", {"release": dict(real, **{"content.text": "y"})}, listed,
             (18, ["release"])),
            ("a program of the build differs as listed", {"other build": real}, listed, (18, ["other build"])),
            ("a list that names only a prefix", {"release": real}, "content\n", (18, ["release"])),
            ("a list with Windows line ends", {"release": real}, "content.real\r\n", (24, []))):
        expect(f"databases across versions: {what}", failed(answers, listing), wanted, wrong)
    expect("databases across versions: what the list allows is said",
           across_versions(built, real, {"content.real", "version"}),
           ([], ["changed since the release, as listed: content.real: expected '2.8782', got '2.8781999999999997'"]),
           wrong)


def selftest_saved(wrong):
    """Files the release saved, with stand-ins for the programs: one wrong answer of each kind is refused."""
    kept = run_lua_case
    golden = as_values(read_lines(os.path.join(GOLDEN, "sqlite-saved.txt")))
    listed = read_lines(os.path.join(GOLDEN, "sqlite-saved.changed-since-release.txt"))
    old = dict(golden, **{name: f"{golden[name]} before" for name in listed})

    def words(answers, writing="", names=("build", "release"), blind=False):
        def stand_in(program, case, work, port, arguments=()):
            if arguments[0].startswith("writeSaved="):
                return {"saved.close": "0"}, writing, ""
            values = dict(answers.get(program["name"], old if program["release"] else golden))
            if "plant=yes" in arguments and not blind:
                values[min(values)] += "-planted"
            return values, "", ""

        with tempfile.TemporaryDirectory() as folder:
            checks = Checks(quiet=True)
            programs = [program(name, [], "built-in", {"lsqlite3"}, [], is_release=name == "release") for name in names]
            globals()["run_lua_case"] = stand_in
            try:
                check_sqlite_saved(programs, Goldens(GOLDEN, folder, checks), checks, folder)
            finally:
                globals()["run_lua_case"] = kept
            return {word: found for word, found in checks.names.items() if found and word != "ok"}

    build, release = "sqlite-saved in build", "sqlite-saved in release, against the build"
    for what, got, wanted in (
            ("right answers", words({}), {}),
            ("the release cannot write them", words({}, "exit 1"), {"FAIL": ["sqlite-saved written by release"]}),
            ("no release", words({}, names=("build",)), {"UNTESTED": ["sqlite-saved"]}),
            ("a planted answer nobody sees", words({}, blind=True),
             {"FAIL": [f"sqlite-saved in {name}, planted wrong answer" for name in ("build", "release")]}),
            *((f"the build answers {name} as the release", words({"build": dict(golden, **{name: old[name]})}),
               {"FAIL": [build]}) for name in listed),
            *((f"the release answers {name} as the build", words({"release": dict(old, **{name: golden[name]})}),
               {"FAIL": [release]}) for name in listed),
            *((f"the build reads {name} wrong", words({"build": dict(golden, **{name: "x"})}), {"FAIL": [build]})
              for name in sorted(set(golden) - set(listed)))):
        expect(f"saved files: {what}", got, wanted, wrong)


def selftest_everyday(wrong):
    """The everyday questions of sqlite-answers, which start at q134: each answer that changed is refused when a program
    of the build gives another one, and when the release gives the build's."""
    golden = as_values(read_lines(os.path.join(GOLDEN, "sqlite-answers.txt")))
    listed = read_lines(os.path.join(GOLDEN, "sqlite-answers.changed-since-release.txt"))
    old = dict(golden, **{name: f"{golden[name]} before" for name in listed})
    everyday = [name for name in listed if name >= "q134"]
    expect("everyday queries whose answer changed", sorted(golden[name].split(" => ")[0] for name in everyday), [
        "ALTER TABLE score ADD COLUMN level INTEGER DEFAULT 0 CHECK(level>0)",
        "CREATE TABLE bag(returning)", "CREATE TABLE sack(nothing)", "INSERT INTO visit VALUES('2020-01-01')",
        "PRAGMA table_info(typed)", "SELECT 2 IN ((SELECT id FROM player)), 2 IN (SELECT id FROM player)",
        "SELECT NOT 0.5, 0.5 AND 1, 0.5 OR 0",
        "SELECT best.name AS name FROM (SELECT id, name, points FROM player ORDER BY points DESC) best "
        "JOIN item ON item.player=best.id",
        "SELECT count(*) FROM level WHERE open='true'",
        "SELECT datetime('now','localtime','localtime')=datetime('now','-5 hours'), "
        "datetime('now','localtime','localtime')=datetime('now','-10 hours')",
        "SELECT datetime('now','utc')=datetime('now'), datetime('now','utc')=datetime('now','+5 hours')",
        "SELECT item.id, names.id FROM item JOIN names ON names.id=item.player WHERE item.id=1",
        "SELECT name FROM player GROUP BY team",
        "SELECT name, count(*) FROM player GROUP BY team",
        "SELECT names.id FROM names WHERE names.id=1", "SELECT open, done FROM level",
        "SELECT p.id FROM (SELECT id FROM player) p WHERE p.id=1",
        "SELECT player.name FROM player LEFT JOIN item ON item.player=player.id WHERE item.qty>4",
        "SELECT printf('%.2f',0.285)"], wrong)

    def words(method, values):
        with tempfile.TemporaryDirectory() as folder:
            checks = Checks(quiet=True)
            getattr(Goldens(GOLDEN, folder, checks), method)("sqlite-answers", method, values)
            return [word for word, names in checks.names.items() for _ in names]

    expect("everyday queries, right answers", (words("compare", golden), words("compare_release", old)),
           (["ok"], ["ok"]), wrong)
    for name in everyday:
        expect(f"everyday queries: {name} wrong in the build, and unchanged in the release",
               (words("compare", dict(golden, **{name: old[name]})),
                words("compare_release", dict(old, **{name: golden[name]}))), (["FAIL"], ["FAIL"]), wrong)


def selftest_fips(wrong):
    """The FIPS run with stand-ins for the registry, Windows' answer and the digests: what it says, and that the
    registry always gets back what it had."""
    kept = {name: globals()[name] for name in ("fips_value", "set_fips_value", "fips_mode", "check_crypto")}

    def run_with(before, on, fails=False, asking_fails=False):
        """(words, the value during the digests or None when they did not run, the value after)."""
        registry, during = {"value": before}, []

        def mode():
            if asking_fails:
                raise OSError("no process")
            return registry["value"] == FIPS_ON and on, "x"

        def digests(program, checks, label=""):
            during.append(registry["value"])
            if fails:
                raise OSError("stopped")
            checks.record(f"{label}digest md5", True)

        checks = Checks(quiet=True)
        globals().update(fips_value=lambda: registry["value"],
                         set_fips_value=lambda value: registry.update(value=value),
                         fips_mode=mode, check_crypto=digests)
        try:
            with contextlib.suppress(OSError):
                check_crypto_fips("check-crypto.exe", checks)
        finally:
            globals().update(kept)
        words = sorted(word for word, names in checks.names.items() for _ in names)
        return words, during[0] if during else None, registry["value"]

    for what, got, wanted in (
            ("a value was there", run_with((0, 4), True), (["ok"], FIPS_ON, (0, 4))),
            ("no value was there", run_with(None, True), (["ok"], FIPS_ON, None)),
            ("Windows says it is not on", run_with(None, False), (["UNTESTED"], None, None)),
            ("Windows says it is not on, a value was there", run_with((0, 4), False), (["UNTESTED"], None, (0, 4))),
            ("the digests stop half way", run_with(None, True, fails=True), ([], FIPS_ON, None)),
            ("Windows cannot be asked", run_with((0, 4), True, asking_fails=True), ([], None, (0, 4)))):
        expect(f"FIPS policy: {what}", got, wanted, wrong)


def selftest_crypto_library(wrong):
    """The search for Crypto++ in the programs' bytes."""
    clean, old = b"MZ..BCRYPT.dll..", b"MZ..CryptoPP..bcrypt.dll.."

    def words(built, sample):
        return [(word, name.split(" in ", 1)[1]) for word, name, _ in crypto_library_words(built, sample)]

    release = f"the release's {NATIVE_DLL}"
    for what, built, sample, wanted in (
            ("absent, seen in the release", {"a": clean, "b": clean}, old,
             [("ok", release), ("ok", "a"), ("ok", "b")]),
            ("present in one program", {"a": clean, "b": old}, old, [("ok", release), ("ok", "a"), ("FAIL", "b")]),
            ("bcrypt.dll not named", {"a": b"MZ...."}, old, [("ok", release), ("FAIL", "a")]),
            ("a program not built", {"a": None}, old, [("ok", release), ("FAIL", "a")]),
            ("not seen in the release either", {"a": clean}, clean, [("UNTESTED", release), ("UNTESTED", "a")]),
            ("no release", {"a": clean, "b": old}, None, [("UNTESTED", release), ("UNTESTED", "a"), ("FAIL", "b")])):
        expect(f"Crypto++ search: {what}", words(built, sample), wanted, wrong)


def selftest_pack(wrong):
    """What an Android pack is called when it fails, and that every failure is planted, with stand-ins for the rest."""
    kept = {name: globals()[name] for name in ("android_template", "template_is_pinned", "build_app", "check_downloads",
                                               "find_release", "pack_environment", "pack_one", "pack_linked",
                                               "plant_step_failure", "plant_wrong_sum", "plant_wrapper")}
    drive = os.environ.get("SystemDrive")
    refusal = "Dependency verification failed for configuration ':app:x'\nOne artifact failed verification: a.jar\n"
    with tempfile.TemporaryDirectory() as folder:
        def words(code, output, outside):
            checks = Checks(quiet=True)
            globals().update(build_app=lambda *_: (code, output, os.path.join(folder, "none.apk"), 1),
                             check_downloads=lambda *_, **__: outside)
            pack_one("android", argparse.Namespace(label="x"), folder, "", "", folder, folder,
                     {"GRADLE_USER_HOME": folder}, checks)
            return {word: names for word, names in checks.names.items() if names and word != "ok"}

        try:
            globals().update(android_template=lambda sdk: "", template_is_pinned=lambda *_: True)
            for what, got, wanted in (
                    ("stopped at a new file", words(1, refusal, True), {"PINS NEEDED": ["android pack"]}),
                    ("a new file, but another failure", words(1, "failed to find target android-36\n", True),
                     {"FAIL": ["android pack"]}),
                    ("a new file, stopped at its limit", words(None, refusal, True), {"FAIL": ["android pack"]}),
                    ("a new file that was not refused", words(0, "", True), {"FAIL": ["android pack"]}),
                    ("a failure with every file listed", words(1, refusal, False), {"FAIL": ["android pack"]})):
                expect(f"android pack: {what}", got, wanted, wrong)

            ran = []
            os.environ["SystemDrive"] = folder
            globals().update(find_release=lambda sdk: folder, pack_environment=lambda *_: {},
                             pack_one=lambda target, *_: ran.append(target),
                             plant_wrong_sum=lambda *_: ran.append("wrong sum"),
                             plant_wrapper=lambda *_: ran.append("wrapper"),
                             plant_step_failure=lambda name, *_: ran.append(name),
                             pack_linked=lambda *_: ran.append("linked folder"))
            with contextlib.redirect_stdout(None):
                pack(argparse.Namespace(sdk="", out=folder, android_sdk=None, label="x", record=False,
                                        targets=["android"]))
            expect("an android pack plants every failure", ran,
                   ["android", "damaged template", "missing template", "missing libraries", "wrong sum", "wrapper",
                    "linked folder"], wrong)
        finally:
            globals().update(kept)
            if drive is None:
                os.environ.pop("SystemDrive", None)
            else:
                os.environ["SystemDrive"] = drive


def failed_checks(check):
    """The names a check records as failed."""
    checks = Checks(quiet=True)
    check(checks)
    return checks.names["FAIL"]


def selftest_step(wrong):
    """The Android packager's step before Gradle: its commands, the folder it leaves, and where a damaged SDK stops."""
    unpack = 'Prepackage: running: "C:\\sdk\\7za.exe" x -y "C:\\sdk\\t.zip" -o"{}"'
    package = 'Prepackage: running: "C:\\sdk\\7za.exe" a -tzip "C:\\t\\input.zip" "C:\\t\\*" -x!resource.car'
    gradle = 'Build: running: cmd /c gradlew.bat'
    ant = 'Prepackage: running: "java.exe" org.apache.tools.ant.launch.Launcher'
    unpacked, zipped = "android template unpacked by 7za.exe", "android input.zip made by 7za.exe"
    for what, lines, wanted in (
            ("as they must be", [unpack, package, gradle], []),
            ("an Ant launch", [ant, unpack, package, gradle], ["android ant launches"]),
            ("no step", [gradle], [unpacked, zipped]),
            ("not unpacked", [package, gradle], [unpacked]),
            ("not zipped", [unpack, gradle], [zipped]),
            ("unpacked twice", [unpack, unpack, package, gradle], [unpacked]),
            ("no Gradle", [unpack, package], ["android gradle launches"])):
        expect(f"android commands: {what}", failed_checks(lambda checks: check_commands(lines, 0, checks)), wanted,
               wrong)

    with tempfile.TemporaryDirectory() as folder:
        sdk, kept = os.path.join(folder, "sdk"), os.path.join(folder, "kept")
        template, libraries = android_template(sdk), android_libraries(sdk)
        files = {"template/setup.bat": "setup " * 200, GRADLE_WRITES[0]: "template's", GRADLE_WRITES[1]: "template's",
                 "template/app/libs/other.jar": "template's", "sdk/licenses/x": "x"}
        write_text(os.path.join(libraries, "Corona.aar"), "library")
        write_text(os.path.join(libraries, "other.jar"), "libraries' own")
        os.makedirs(os.path.dirname(template))
        with zipfile.ZipFile(template, "w", zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("template/", "")
            for name, text in files.items():
                archive.writestr(name, text)
        aar, other, setup = "template/app/libs/Corona.aar", "template/app/libs/other.jar", "template/setup.bat"
        left = {**files, aar: "library", other: "libraries' own"}

        def problems(in_folder=None, in_zip=None):
            """Of a folder as the step and Gradle leave it, but for these files: None takes one away."""
            shutil.rmtree(kept, ignore_errors=True)
            for name, text in {**left, GRADLE_WRITES[0]: "Gradle's", **(in_folder or {})}.items():
                if text is not None:
                    write_text(os.path.join(kept, *name.split("/")), text)
            with zipfile.ZipFile(os.path.join(kept, "input.zip"), "w") as archive:
                for name, text in {**left, **(in_zip or {})}.items():
                    if text is not None:
                        archive.writestr(name, text)
            return step_problems(step_files(sdk), kept)

        for what, got, wanted in (
                ("as it must be", problems(), []),
                ("one file less", problems({setup: None}), [f"{setup}: not in the folder"]),
                ("one file changed", problems({setup: "other"}), [f"{setup}: differs in the folder"]),
                ("no Corona.aar", problems({aar: None}), [f"{aar}: not in the folder"]),
                ("the template's library, not the SDK's", problems({other: "template's"}),
                 [f"{other}: differs in the folder"]),
                ("no manifest", problems({GRADLE_WRITES[0]: None}), [f"{GRADLE_WRITES[0]}: not in the folder"]),
                ("one file less in input.zip", problems(None, {aar: None}), [f"{aar}: not in input.zip"]),
                ("one file changed in input.zip", problems(None, {GRADLE_WRITES[0]: "Gradle's"}),
                 [f"{GRADLE_WRITES[0]}: differs in input.zip"]),
                ("resource.car in input.zip", problems(None, {"resource.car": "x"}), ["resource.car: in input.zip"])):
            expect(f"android folder: {what}", got, wanted, wrong)
        problems()
        name = "step"
        expect("android folder: found by the log",
               failed_checks(lambda checks: check_step(sdk, [unpack.format(kept)], checks, name)), [], wrong)
        expect("android folder: not in the log", failed_checks(lambda checks: check_step(sdk, [gradle], checks, name)),
               [f"{name} names its folder"], wrong)
        os.remove(os.path.join(kept, "input.zip"))
        expect("android folder: no input.zip", step_problems(step_files(sdk), kept), ["no input.zip"], wrong)
        write_text(os.path.join(kept, "input.zip"), "PK")
        expect("android folder: input.zip is cut", len(step_problems(step_files(sdk), kept)), 1, wrong)
        with set_aside(os.path.join(libraries, "Corona.aar")):
            expect("android folder: the SDK has no Corona.aar", step_problems(step_files(sdk), kept)[0],
                   "the SDK has no Corona.aar", wrong)

        before = file_hash(template)
        with set_aside(template, damage_zip), zipfile.ZipFile(template) as archive:
            expect("a damaged template", (os.path.getsize(template) == os.path.getsize(template + ".kept"),
                                          archive.testzip() is not None), (True, True), wrong)
        expect("the SDK's template is put back", (file_hash(template), os.path.exists(template + ".kept")),
               (before, False), wrong)
        with set_aside(libraries):
            expect("the SDK's libraries are taken away", os.path.exists(libraries), False, wrong)
        expect("the SDK's libraries are put back", sorted(listed_files(libraries)), ["Corona.aar", "other.jar"], wrong)

        none = os.path.join(folder, "none.apk")
        said = (f"ERROR: {UNPACK_FAILED}C:\\sdk\\\\Resources\\..\\Native\\Corona\\android\\resource\\"
                "android-template.zip\n")
        for what, code, output, made, wanted in (
                ("stops and names the file", 1, said, none, True),
                ("names another file", 1, said.replace("resource\\", ""), none, False),
                ("says nothing", 1, "", none, False),
                ("ends well", 0, said, none, False),
                ("stopped at its limit", None, said, none, False),
                ("an APK all the same", 1, said, template, False),
                ("Gradle ran", 1, said + gradle, none, False)):
            expect(f"a planted failure: {what}", stopped_by_step(code, output, made, UNPACK_FAILED, template), wanted,
                   wrong)

        log = io.StringIO()
        with contextlib.redirect_stdout(log):
            print_apk("x-android.files.txt", template, Checks())
            print_file("a.txt", b"a\n")
        entry = f"|sdk/licenses/x 1 {hashlib.sha256(b'x').hexdigest()}|"
        expect("the APK's list is in the log", entry in log.getvalue().splitlines(), True, wrong)
        expect("from-log leaves the APK's list alone", list(files_in_log(log.getvalue())), ["a.txt"], wrong)


def selftest_android_packs(wrong):
    """The Android pack, the planted failures and the linked folder from start to end, with a made-up packager that
    does its step on a small SDK, and with stand-ins for what only Windows has."""
    kept = {name: globals()[name] for name in ("run", "preference", "link_folder", "template_is_pinned",
                                               "check_downloads", "verify_android", "pack", "pin_template")}
    arguments, preferences = sys.argv, {}

    @contextlib.contextmanager
    def set_preference(name, value):
        preferences[name] = value
        try:
            yield
        finally:
            del preferences[name]

    with tempfile.TemporaryDirectory() as folder:
        sdk, aar = os.path.join(folder, "sdk"), os.path.join("template", "app", "libs", "Corona.aar")
        write_text(os.path.join(android_libraries(sdk), "Corona.aar"), "library")
        os.makedirs(os.path.dirname(android_template(sdk)))
        with zipfile.ZipFile(android_template(sdk), "w") as archive:
            archive.writestr("template/setup.bat", "setup " * 200)

        def result(check, fault=""):
            """What a check records as failed when the packager has that fault, and the log."""
            work = tempfile.mkdtemp(dir=folder)

            def packager(command, seconds, env, cwd):
                root = sdk if fault == "not through the link" else env["CORONA_PATH"]
                left = os.path.join(env["TEMP"], "left")
                apk = os.path.join(cwd, "out", os.path.basename(env["TEMP"]), PACKS["android"]["output"])
                lines = [f'Prepackage: running: "{root}7za.exe" x -y "{root}t.zip" -o"{left}"']
                failure = "failed to unpack the Android template " + android_template(root)
                try:
                    with zipfile.ZipFile(android_template(sdk)) as archive:
                        archive.extractall(left)
                    failure = "failed to copy the Android libraries from " + android_libraries(root)
                    shutil.copytree(android_libraries(sdk), os.path.join(left, os.path.dirname(aar)))
                    names = listed_files(left)
                    with zipfile.ZipFile(os.path.join(left, "input.zip"), "w") as archive:
                        for name in names:
                            archive.write(os.path.join(left, name), name)
                    lines.append(f'Prepackage: running: "{root}7za.exe" a -tzip "input.zip"')
                    failure = ""
                except (OSError, zipfile.BadZipFile):
                    lines.append(f"ERROR: {failure}")
                if fault == "runs Ant":
                    lines.append("Prepackage: running: java org.apache.tools.ant.launch.Launcher")
                if fault == "loses a library":
                    os.remove(os.path.join(left, aar))
                if not failure or fault == "goes on":
                    lines.append("Build: running: gradlew.bat")
                if not failure and fault != "Gradle fails":
                    with zipfile.ZipFile(apk, "w") as archive:
                        archive.writestr("classes.dex", "x")
                if preferences.get("retainBuildTmpDir") != "1":
                    shutil.rmtree(left, ignore_errors=True)
                return 0 if os.path.exists(apk) else 1, "\n".join(lines)

            globals()["run"] = packager
            env = {"GRADLE_USER_HOME": work, "TEMP": os.path.join(work, "t"), "CORONA_PATH": sdk + os.sep}
            checks, log = Checks(), io.StringIO()
            with contextlib.redirect_stdout(log):
                check(work, env, checks)
            return checks.names["FAIL"], log.getvalue()

        def main_pack(work, env, checks):
            pack_one("android", argparse.Namespace(label="x", ant_launches=0), sdk, "", "", work, work, env, checks)

        def linked_pack(work, env, checks):
            pack_linked(sdk, "", work, work, "x", env, checks)

        try:
            globals().update(preference=set_preference, link_folder=lambda link, target: os.mkdir(link),
                             template_is_pinned=lambda *_: True, check_downloads=lambda *_, **__: False,
                             verify_android=lambda *_: None)
            failed, log = result(main_pack)
            expect("an android pack: as it must be", failed, [], wrong)
            expect("an android pack: the APK's list", "windows-check: apk: x-android.files.txt: 1 lines" in log, True,
                   wrong)
            for name, place, alter, message in STEP_PLANTS:
                def plant(work, env, checks):
                    plant_step_failure(name, place(sdk), alter, message, "", "", work, work, "x", env, checks)
                expect(f"a planted pack, {name}: stops", result(plant)[0], [], wrong)
                expect(f"a planted pack, {name}: goes on", result(plant, "goes on")[0],
                       [f"android stops before Gradle: {name}"], wrong)
            for what, check, fault, wanted in (
                    ("an android pack", main_pack, "runs Ant", ["android ant launches"]),
                    ("an android pack", main_pack, "loses a library", ["android step before Gradle"]),
                    ("a linked pack", linked_pack, "", []),
                    ("a linked pack", linked_pack, "Gradle fails", []),
                    ("a linked pack", linked_pack, "not through the link", ["android linked folder is used"]),
                    ("a linked pack", linked_pack, "loses a library", ["android step with a linked folder"])):
                expect(f"{what}: {fault or 'as it must be'}", result(check, fault)[0], wanted, wrong)

            levels = []
            globals()["run"] = lambda *_, **__: levels.append(preferences["debugBuildProcess"]) or (1, "")
            globals()["pin_template"] = lambda *_: None
            work = tempfile.mkdtemp(dir=folder)
            with contextlib.redirect_stdout(None):
                plant_wrong_sum(sdk, "", "", work, work, "x", {"TEMP": os.path.join(work, "t")}, Checks())
            expect("the planted sum packs at the level that hides 7za.exe's output", levels, ["1"], wrong)

            given = []
            globals()["pack"] = given.append
            sys.argv = ["windows-check.py", "pack", "--sdk", "x", "--out", "x", "--label", "x", "android"]
            main()
            expect("a pack expects no Ant launch", [args.ant_launches for args in given], [0], wrong)
        finally:
            globals().update(kept)
            sys.argv = arguments


def selftest_assemble(wrong):
    """The SDK folder of a made-up release and build: nothing of Apache Ant, and the build's own test library."""
    def assembled(in_build=(), without=()):
        with tempfile.TemporaryDirectory() as folder:
            release, engine = os.path.join(folder, "release"), os.path.join(folder, "engine")
            built = os.path.join(engine, "platform", "windows", "Bin")
            for name in ("Corona Simulator.exe", TEST_JAR, *ANT_FILES):
                write_text(os.path.join(release, name), "release")
            os.makedirs(os.path.join(release, "Native", "Corona", "win", "bin"))
            os.makedirs(os.path.dirname(android_template(release)))
            with zipfile.ZipFile(android_template(release), "w") as archive:
                archive.writestr("template/" + WRAPPER, "distributionUrl=x\n")
            for name in {"Corona/Corona Simulator.exe", "Corona/lfs.dll", "Corona/CoronaBuilder.exe", "Lua/lua.exe",
                         "Lua/lua.dll", "Lua/luac.exe", "Corona/" + TEST_JAR, *in_build}.difference(without):
                write_text(os.path.join(built, name), "build")
            log = io.StringIO()
            with contextlib.redirect_stdout(log):
                code = assemble(argparse.Namespace(engine=engine, release=release, sdk=os.path.join(folder, "sdk")))
            return code, re.findall(r"windows-check: FAIL: assemble: ([^:\n]+): ", log.getvalue())

    expect("an assembled folder", assembled(), (0, []), wrong)
    # Written out, so that a name lost from ANT_FILES is seen.
    for name in ("Resources/ant.jar", "Resources/ant-launcher.jar", "Resources/AntInvoke.jar",
                 "Resources/AntLiveManifest.jar", "Resources/build.xml", "APACHE LICENSE", "APACHE NOTICE"):
        expect(f"an assembled folder with {name}", assembled(in_build=["Corona/" + name]),
               (1, ["no file of Apache Ant"]), wrong)
    expect("an assembled folder without the build's test library", assembled(without=["Corona/" + TEST_JAR]),
           (1, [TEST_JAR]), wrong)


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
    sub.add_argument("--fips", action="store_true")
    mode("assemble", assemble, "--engine", "--release", "--sdk")
    sub = mode("pack", pack, "--sdk", "--out", "--label")
    sub.add_argument("--android-sdk")
    sub.add_argument("--ant-launches", type=int, default=0)
    sub.add_argument("--record", action="store_true")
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
