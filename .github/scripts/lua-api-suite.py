#!/usr/bin/env python3
"""lua-api-suite: run the Lua API cases in the Simulator and compare what they print with golden files.

Modes:

    run --simulator <binary> [--platform mac] [--record] [--background] [case ...]
                    run every case (or the named ones), each in its own Simulator process, and compare its
                    SUITE CHECK lines with golden/<platform>/<case>.txt.
                    --record    write the golden files from this run instead, for the cases that ended
                                PASS-shaped (exit 0, a DONE line, well-formed CHECK lines); a run without it
                                never writes a golden.
                    --background run a copy of the Simulator's .app marked LSUIElement (no Dock icon, never
                                the front app at launch), signed ad hoc; macOS only.
    selftest        check the runner against a stub simulator (selftest/); needs no Simulator.

Layout, under .github/lua-api-suite (or --suite-dir):

    harness.lua                     copied into every case's project; prints the SUITE lines
    cases/<case>/main.lua           one case: a Solar2D project; an optional case.lua holds one line,
                                    platforms = { "android" }, naming the only platforms the case runs on;
                                    an optional args file holds launch arguments, one per line, that the
                                    Simulator gets after the runner's own (empty lines are skipped)
    golden/<platform>/<case>.txt    the case's CHECK lines as sorted name=value lines

Each case's project is a fresh temporary copy of its folder plus harness.lua and a generated suite_env.lua
(the case name and the port of the run's local HTTP server, which serves FIXTURE_BODY at FIXTURE_PATH).
The Simulator runs with LC_ALL=C and TZ=UTC under a per-case alarm, and never with -skin.

Outcomes: PASS; FAIL (a golden mismatch, a missing golden, a Lua error, a non-zero exit, no DONE line, a
repeated or malformed CHECK line; in a run of every case, also a golden with no case); CRASH (exit 139 or any
signal); HANG (the alarm fired, exit 142); UNTESTED (the case cannot run on this platform; it never counts as PASS).

Exit: 0 no case is FAIL, CRASH or HANG; 1 one is (or a selftest expectation was wrong); 2 cannot check
(no Simulator binary, no cases, an unknown case, a failed --background copy, every case UNTESTED).
"""

import argparse
import contextlib
import dataclasses
import difflib
import http.server
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
SUITE_DIR = os.path.join(SCRIPTS, "..", "lua-api-suite")
SELFTEST_DIR = os.path.join(SUITE_DIR, "selftest")
PLATFORMS = ("mac",)
ALARM_SECONDS = 30
# How long after the alarm the runner kills a Simulator that ignored SIGALRM.
ALARM_GRACE_SECONDS = 15
SIMULATOR_ARGS = ["-ApplePersistenceIgnoreState", "YES", "-no-console", "YES", "-allowLuaExit", "YES"]
BACKGROUND_BUNDLE_ID = "com.example.lua-api-suite.simulator"
SERVER_HOST = "127.0.0.1"
FIXTURE_PATH = "/fixture.txt"
FIXTURE_BODY = b"golden\n"
CASE_NAME = re.compile(r"[A-Za-z0-9_-]+")
SUITE_LINE = re.compile(r"SUITE (START|CHECK|INFO|DONE)(?: (.*))?")
CHECK_LINE = re.compile(r"([^\s=]+)=(.*)")
DESCRIPTOR = re.compile(r'platforms\s*=\s*\{\s*((?:"[a-z]+"\s*,?\s*)*)\}')
SANDBOX_LINE = re.compile(r"Project sandbox folder:\s+(.+)")
SANDBOX_ROOT = os.path.join("~", "Library", "Application Support", "Corona Simulator")
OUTPUT_TAIL_LINES = 40


class SuiteError(Exception):
    pass


class CaseError(Exception):
    pass


@dataclasses.dataclass
class Result:
    case: str
    outcome: str
    reason: str = ""
    details: list = dataclasses.field(default_factory=list)
    output: str = ""
    golden: bytes = None  # the golden a --record run writes once every case has ended


@dataclasses.dataclass
class Context:
    suite_dir: str
    platform: str
    simulator: str
    work: str
    port: int
    alarm: int
    record: bool


# ---------------------------------------------------------------- the local HTTP server

class FixtureHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != FIXTURE_PATH:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(FIXTURE_BODY)))
        self.end_headers()
        self.wfile.write(FIXTURE_BODY)

    def log_message(self, *args):
        pass


@contextlib.contextmanager
def fixture_server():
    """One server per run on an ephemeral port, so two runs never share one; stopped on any exit."""
    server = http.server.ThreadingHTTPServer((SERVER_HOST, 0), FixtureHandler)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        yield server.server_address[1]
    finally:
        server.shutdown()
        server.server_close()


# ---------------------------------------------------------------- cases

def list_cases(suite_dir, names):
    cases_dir = os.path.join(suite_dir, "cases")
    available = sorted(n for n in os.listdir(cases_dir)
                       if os.path.isfile(os.path.join(cases_dir, n, "main.lua"))) if os.path.isdir(cases_dir) else []
    bad = [n for n in available if not CASE_NAME.fullmatch(n)]
    if bad:
        raise SuiteError(f"case folder names are letters, digits, '_' and '-': {', '.join(bad)}")
    if not names:
        if not available:
            raise SuiteError(f"no cases in {cases_dir}")
        return available
    unknown = [n for n in names if n not in available]
    if unknown:
        raise SuiteError(f"no such case: {', '.join(unknown)}")
    return list(dict.fromkeys(names))


def goldens_without_case(suite_dir, platform, cases):
    """The names of the golden files whose case is gone."""
    folder = os.path.join(suite_dir, "golden", platform)
    names = sorted(os.listdir(folder)) if os.path.isdir(folder) else []
    return [n[:-len(".txt")] for n in names if n.endswith(".txt") and n[:-len(".txt")] not in cases]


def case_platforms(case_dir):
    """None when the case runs on every platform, else the platforms its case.lua names."""
    path = os.path.join(case_dir, "case.lua")
    if not os.path.exists(path):
        return None
    try:
        with open(path, encoding="utf-8") as f:
            code = re.sub(r"--[^\n]*", "", f.read()).strip()
    except (OSError, UnicodeDecodeError) as e:
        raise CaseError(f"cannot read case.lua: {e}")
    match = DESCRIPTOR.fullmatch(code)
    if not match:
        raise CaseError('case.lua must hold one line: platforms = { "<platform>", ... }')
    return re.findall(r'"([a-z]+)"', match.group(1))


def case_args(case_dir):
    """The case's own launch arguments: the non-empty lines of its args file, in order; none without one."""
    path = os.path.join(case_dir, "args")
    if not os.path.exists(path):
        return []
    try:
        with open(path, encoding="utf-8") as f:
            return [line for line in f.read().splitlines() if line]
    except (OSError, UnicodeDecodeError) as e:
        raise CaseError(f"cannot read args: {e}")


def lua_string(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def make_project(case, ctx):
    """A fresh copy of the case with harness.lua and suite_env.lua; the folder is named after the case."""
    project = os.path.join(ctx.work, "cases", case)
    try:
        shutil.copytree(os.path.join(ctx.suite_dir, "cases", case), project)
        shutil.copy(os.path.join(ctx.suite_dir, "harness.lua"), project)
        with open(os.path.join(project, "suite_env.lua"), "w", encoding="utf-8") as f:
            f.write(f"return {{ case = {lua_string(case)}, host = {lua_string(SERVER_HOST)}, port = {ctx.port} }}\n")
    except shutil.Error as e:
        raise CaseError(f"cannot copy the case: {e.args[0][0][2]}")
    except OSError as e:
        raise CaseError(f"cannot copy the case: {e}")
    return project


# ---------------------------------------------------------------- the Simulator process

def launch(simulator, project, alarm, extra_args=()):
    """Run one Simulator process under the alarm; return (exit code, output, killed by the runner's backstop)."""
    command = ["perl", "-e", "alarm shift; exec @ARGV or exit 127", str(alarm), simulator,
               *SIMULATOR_ARGS, *extra_args, "-project", os.path.join(project, "main.lua")]
    env = dict(os.environ, LC_ALL="C", TZ="UTC")
    process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, env=env)
    try:
        try:
            output, _ = process.communicate(timeout=alarm + ALARM_GRACE_SECONDS)
            killed = False
        except subprocess.TimeoutExpired:
            process.kill()
            output, _ = process.communicate()
            killed = True
    finally:
        if process.poll() is None:
            process.kill()
            process.wait()
    return process.returncode, output.decode("utf-8", errors="replace"), killed


def remove_sandbox(output, project):
    """The Simulator makes a sandbox folder per project path; each case's path is new, so drop the one it made."""
    root = os.path.expanduser(SANDBOX_ROOT)
    for line in output.splitlines():
        match = SANDBOX_LINE.fullmatch(line.strip())
        if not match:
            continue
        path = os.path.expanduser(match.group(1))
        if os.path.dirname(path) == root and os.path.basename(path).startswith(os.path.basename(project) + "-"):
            shutil.rmtree(path, ignore_errors=True)


def background_copy(binary, work):
    """Clone the .app holding the binary, mark it LSUIElement, give it its own bundle id (so its own preferences)
    and sign it ad hoc; return the clone's binary."""
    if sys.platform != "darwin":
        raise SuiteError("--background runs on macOS only")
    macos = os.path.dirname(binary)
    contents = os.path.dirname(macos)
    app = os.path.dirname(contents)
    if os.path.basename(macos) != "MacOS" or os.path.basename(contents) != "Contents" or not app.endswith(".app"):
        raise SuiteError(f"--background needs a binary inside an .app (<name>.app/Contents/MacOS/<binary>): {binary}")
    clone = os.path.join(work, "background", os.path.basename(app))
    os.makedirs(os.path.dirname(clone))
    if subprocess.run(["cp", "-Rc", app, clone], capture_output=True).returncode != 0:
        shutil.rmtree(clone, ignore_errors=True)
        run_tool(["cp", "-R", app, clone], "cannot copy the app for --background")
    plist = os.path.join(clone, "Contents", "Info.plist")
    run_tool(["plutil", "-replace", "LSUIElement", "-bool", "YES", plist], "cannot mark the app copy LSUIElement")
    run_tool(["plutil", "-replace", "CFBundleIdentifier", "-string", BACKGROUND_BUNDLE_ID, plist],
             "cannot rename the app copy")
    run_tool(["codesign", "-f", "-s", "-", "--deep", clone], "cannot sign the app copy")
    run_tool(["codesign", "-v", clone], "the app copy's signature does not verify")
    return os.path.join(clone, "Contents", "MacOS", os.path.basename(binary))


def run_tool(command, message):
    done = subprocess.run(command, capture_output=True, text=True)
    if done.returncode != 0:
        raise SuiteError(f"{message}: {(done.stderr or done.stdout).strip()}")


# ---------------------------------------------------------------- outcomes

def signal_of(code):
    if code < 0:
        return -code
    if code > 128:
        return code - 128
    return None


def parse_output(case, output):
    """The CHECK lines as name=value strings, plus the reason the output is not PASS-shaped (or "")."""
    started = done = False
    checks, names, problems = [], set(), []
    for line in output.splitlines():
        match = SUITE_LINE.fullmatch(line.rstrip("\r"))
        if not match:
            continue
        kind, rest = match.group(1), match.group(2) or ""
        if kind == "START":
            started = started or rest == case
        elif kind == "DONE":
            done = True
        elif kind == "CHECK":
            check = CHECK_LINE.fullmatch(rest)
            if not check:
                problems.append(f"malformed CHECK line: {rest}")
            elif check.group(1) in names:
                problems.append(f"CHECK name printed twice: {check.group(1)}")
            else:
                names.add(check.group(1))
                checks.append(rest)
    if not started:
        problems.insert(0, f"no SUITE START {case} line")
    if not done:
        problems.insert(0, "exit 0 with no SUITE DONE line")
    return checks, "; ".join(problems)


def golden_text(checks):
    return "".join(line + "\n" for line in sorted(checks)).encode("utf-8")


def classify(case, code, output, killed, ctx):
    tail = output.splitlines()[-OUTPUT_TAIL_LINES:]
    sig = signal_of(code)
    if killed or sig == signal.SIGALRM:
        return Result(case, "HANG", f"the {ctx.alarm} s alarm fired", tail, output)
    if sig:
        return Result(case, "CRASH", f"exit {code} (signal {sig})", tail, output)
    if code != 0:
        return Result(case, "FAIL", f"exit {code}", tail, output)
    checks, problem = parse_output(case, output)
    if problem:
        return Result(case, "FAIL", problem, tail, output)
    text = golden_text(checks)
    relative = os.path.join("golden", ctx.platform, f"{case}.txt")
    path = os.path.join(ctx.suite_dir, relative)
    if ctx.record:
        return Result(case, "PASS", f"recording {relative}", output=output, golden=text)
    if not os.path.isfile(path):
        return Result(case, "FAIL", "no golden; run --record", output=output)
    with open(path, "rb") as f:
        golden = f.read()
    if golden == text:
        return Result(case, "PASS", output=output)
    diff = difflib.unified_diff(golden.decode("utf-8", errors="replace").splitlines(),
                                text.decode("utf-8").splitlines(), relative, "this run", lineterm="")
    return Result(case, "FAIL", f"differs from {relative}", list(diff), output)


def run_case(case, ctx):
    case_dir = os.path.join(ctx.suite_dir, "cases", case)
    try:
        platforms = case_platforms(case_dir)
        if platforms is not None and ctx.platform not in platforms:
            return Result(case, "UNTESTED", f"runs only on {', '.join(platforms) or 'no platform'}")
        extra_args = case_args(case_dir)
        project = make_project(case, ctx)
    except CaseError as e:
        return Result(case, "FAIL", str(e))
    code, output, killed = launch(ctx.simulator, project, ctx.alarm, extra_args)
    remove_sandbox(output, project)
    return classify(case, code, output, killed, ctx)


# ---------------------------------------------------------------- run

def report(result):
    if result.outcome == "UNTESTED":
        print(f"lua-api-suite: UNTESTED {result.case}: untested by this suite ({result.reason})", flush=True)
        return
    suffix = f": {result.reason}" if result.reason else ""
    print(f"lua-api-suite: {result.outcome} {result.case}{suffix}", flush=True)
    for line in result.details:
        print(f"    {line}")


def summarize(results, platform):
    counts = {o: sum(r.outcome == o for r in results) for o in ("PASS", "FAIL", "CRASH", "HANG", "UNTESTED")}
    print("lua-api-suite: " + ", ".join(f"{n} {o}" for o, n in counts.items()))
    untested = [r for r in results if r.outcome == "UNTESTED"]
    if untested:
        print(f"lua-api-suite: untested by this suite on {platform}: {', '.join(r.case for r in untested)}")
    broken = [r.case for r in results if r.outcome in ("FAIL", "CRASH", "HANG")]
    if broken:
        print(f"lua-api-suite: failed: {', '.join(broken)}")
        return 1
    if len(untested) == len(results):
        print(f"lua-api-suite: no case could run on {platform}")
        return 2
    print("lua-api-suite: passed")
    return 0


def write_goldens(results, suite_dir, platform):
    """Write the goldens a --record run kept. Called only after the last case, so a stopped run writes none."""
    pending = [r for r in results if r.golden is not None]
    if not pending:
        return
    folder = os.path.join(suite_dir, "golden", platform)
    os.makedirs(folder, exist_ok=True)
    for result in pending:
        fd, tmp = tempfile.mkstemp(prefix=f".{result.case}.", suffix=".tmp", dir=folder)
        try:
            with os.fdopen(fd, "wb") as f:
                f.write(result.golden)
            os.chmod(tmp, 0o644)
            os.replace(tmp, os.path.join(folder, f"{result.case}.txt"))
        finally:
            if os.path.exists(tmp):
                os.unlink(tmp)
    print(f"lua-api-suite: recorded {len(pending)} golden file(s) in {os.path.relpath(folder, suite_dir)}", flush=True)


def run_suite(simulator, platform, cases, record=False, background=False, suite_dir=SUITE_DIR, alarm=ALARM_SECONDS):
    """Run the cases; return (exit code, results). Every temporary file goes in one temp dir removed at the end."""
    if not (os.path.isfile(simulator) and os.access(simulator, os.X_OK)):
        raise SuiteError(f"no Simulator binary at {simulator}")
    names = list_cases(suite_dir, cases)
    work = tempfile.mkdtemp(prefix="lua-api-suite-")
    try:
        binary = background_copy(simulator, work) if background else simulator
        with fixture_server() as port:
            ctx = Context(suite_dir, platform, binary, work, port, alarm, record)
            results = []
            for name in names:
                results.append(run_case(name, ctx))
                report(results[-1])
        for name in [] if cases else goldens_without_case(suite_dir, platform, names):
            results.append(Result(name, "FAIL", f"golden/{platform}/{name}.txt has no case"))
            report(results[-1])
        write_goldens(results, suite_dir, platform)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    return summarize(results, platform), results


# ---------------------------------------------------------------- selftest

SELFTEST_ALARM = 2
STUB = os.path.join(SELFTEST_DIR, "stub-simulator.py")
# The outcome each selftest case must end with in a run without --record.
SELFTEST_OUTCOMES = {
    "pass": "PASS", "mismatch": "FAIL", "nogolden": "FAIL", "luaerror": "FAIL", "nodone": "FAIL",
    "duplicate": "FAIL", "baddescriptor": "FAIL", "unreadable": "FAIL", "crash": "CRASH", "segfault": "CRASH",
    "hang": "HANG", "deviceonly": "UNTESTED", "launchargs": "PASS", "unreadableargs": "FAIL",
}
# The cases whose output is PASS-shaped: the only ones --record may write a golden for.
SELFTEST_RECORDED = {"pass", "mismatch", "nogolden", "launchargs"}


def selftest_suite(work, name):
    """A copy of selftest/ to run against, with the real harness.lua and an unreadable file in two cases."""
    suite = os.path.join(work, name)
    shutil.copytree(SELFTEST_DIR, suite)
    shutil.copy(os.path.join(SUITE_DIR, "harness.lua"), suite)
    unreadable = os.path.join(suite, "cases", "unreadable")
    shutil.copytree(os.path.join(suite, "cases", "pass"), unreadable)
    os.chmod(os.path.join(unreadable, "stub.txt"), 0)
    unreadable_args = os.path.join(suite, "cases", "unreadableargs")
    shutil.copytree(os.path.join(suite, "cases", "launchargs"), unreadable_args)
    os.chmod(os.path.join(unreadable_args, "args"), 0)
    return suite


def golden_files(suite):
    folder = os.path.join(suite, "golden", "mac")
    found = {}
    for name in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
        with open(os.path.join(folder, name), "rb") as f:
            found[name] = f.read()
    return found


def info_values(result, key):
    return [m.group(1) for m in re.finditer(rf"^SUITE INFO .*\b{key}=(\S+)", result.output, re.M)]


def outcomes(results):
    return {r.case: r.outcome for r in results}


def check_normal_run(work):
    suite = selftest_suite(work, "normal")
    before = golden_files(suite)
    cases = sorted(SELFTEST_OUTCOMES)
    code, results = run_suite(STUB, "mac", cases, suite_dir=suite, alarm=SELFTEST_ALARM)
    by_case = {r.case: r for r in results}
    return [
        ("every outcome as expected", outcomes(results) == SELFTEST_OUTCOMES),
        ("a run with a FAIL, CRASH or HANG exits 1", code == 1),
        ("a run without --record writes no golden", golden_files(suite) == before),
        ("a mismatch prints a diff", "-value=1" in by_case["mismatch"].details
         and "+value=2" in by_case["mismatch"].details),
        ("a missing golden says to record", by_case["nogolden"].reason == "no golden; run --record"),
        ("a repeated CHECK name fails", "printed twice" in by_case["duplicate"].reason),
        ("the alarm is a HANG", by_case["hang"].reason.startswith(f"the {SELFTEST_ALARM} s alarm")),
        ("an args file gives one launch argument per non-empty line", case_args(
            os.path.join(suite, "cases", "launchargs")) == [
                "-relaunchSimulatorOptionForResourceChangeNotification", "1", "-caseOption", "two words"]),
        ("an args file that cannot be read fails the case",
         by_case["unreadableargs"].reason.startswith("cannot read args")),
        ("a case without an args file gets no launch argument of its own",
         case_args(os.path.join(suite, "cases", "pass")) == []),
    ]


def check_record_run(work):
    suite = selftest_suite(work, "record")
    with open(os.path.join(suite, "golden", "mac", "pass.txt"), "rb") as f:
        committed_pass = f.read()
    shutil.rmtree(os.path.join(suite, "golden"))
    code, _results = run_suite(STUB, "mac", sorted(SELFTEST_OUTCOMES), record=True, suite_dir=suite,
                               alarm=SELFTEST_ALARM)
    recorded = golden_files(suite)
    again_code, again = run_suite(STUB, "mac", sorted(SELFTEST_RECORDED), suite_dir=suite, alarm=SELFTEST_ALARM)
    return [
        ("--record still exits 1 on a FAIL, CRASH or HANG", code == 1),
        ("--record writes goldens only for PASS-shaped cases",
         set(recorded) == {f"{c}.txt" for c in SELFTEST_RECORDED}),
        ("a recorded golden is the sorted CHECK lines", recorded.get("pass.txt") == committed_pass),
        ("a run after --record passes", again_code == 0 and all(r.outcome == "PASS" for r in again)),
    ]


def check_lost_case(work):
    suite = selftest_suite(work, "lost")
    shutil.rmtree(os.path.join(suite, "cases"))
    shutil.copytree(os.path.join(SELFTEST_DIR, "cases", "pass"), os.path.join(suite, "cases", "pass"))
    want = {name[:-len(".txt")]: "FAIL" for name in golden_files(suite)}
    want["pass"] = "PASS"
    code, results = run_suite(STUB, "mac", [], suite_dir=suite, alarm=SELFTEST_ALARM)
    named_code, _results = run_suite(STUB, "mac", ["pass"], suite_dir=suite, alarm=SELFTEST_ALARM)
    return [("a golden with no case fails a run of every case", code == 1 and outcomes(results) == want),
            ("a run of named cases ignores the other goldens", named_code == 0)]


def check_untested_only(work):
    suite = selftest_suite(work, "untested")
    code, results = run_suite(STUB, "mac", ["deviceonly"], suite_dir=suite, alarm=SELFTEST_ALARM)
    return [("a run where every case is UNTESTED cannot pass", code == 2 and outcomes(results) == {
        "deviceonly": "UNTESTED"})]


def check_parallel_runs(work):
    """Two runs at once: each has its own port and its own temporary project."""
    suite = selftest_suite(work, "parallel")
    found = []

    def one_run():
        found.append(run_suite(STUB, "mac", ["pass"], suite_dir=suite, alarm=SELFTEST_ALARM))

    threads = [threading.Thread(target=one_run) for _ in range(2)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    results = [r for _code, rs in found for r in rs]
    ports = {p for r in results for p in info_values(r, "port")}
    projects = {p for r in results for p in info_values(r, "project")}
    return [("two runs at once share no port and no project dir",
             len(results) == 2 and all(r.outcome == "PASS" for r in results)
             and len(ports) == 2 and len(projects) == 2)]


def runner_command(*args):
    return [sys.executable, os.path.abspath(__file__), *args]


def check_missing_simulator(work):
    missing = os.path.join(work, "no-simulator")
    done = subprocess.run(runner_command("run", "--simulator", missing), capture_output=True, text=True)
    return [("a missing Simulator binary exits 2", done.returncode == 2 and "no Simulator binary" in done.stderr)]


def check_killed_run(work):
    """A runner stopped midway removes its temporary dirs, stops the Simulator and writes no golden."""
    suite = selftest_suite(work, "killed")
    shutil.rmtree(os.path.join(suite, "golden"))
    tmp = os.path.join(work, "killed-tmp")
    os.makedirs(tmp)
    pid_file = os.path.join(work, "killed-stub.pid")
    env = dict(os.environ, TMPDIR=tmp, STUB_PID_FILE=pid_file)
    process = subprocess.Popen(runner_command("run", "--simulator", STUB, "--suite-dir", suite, "--record",
                                              "--alarm", "60", "pass", "hang"),
                               env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    # The pass case ends first and is PASS-shaped; stop the runner once hang's stub is up.
    for line in process.stdout:
        if line.startswith("lua-api-suite: PASS pass"):
            break
    deadline = time.time() + 20
    while not live_pid(pid_file) and time.time() < deadline and process.poll() is None:
        time.sleep(0.1)
    process.terminate()
    code = process.wait(timeout=20)
    process.stdout.close()
    stub_gone = True
    if os.path.exists(pid_file):
        with open(pid_file, encoding="utf-8") as f:
            stub_pid = int(f.read())
        time.sleep(0.2)
        try:
            os.kill(stub_pid, 0)
            stub_gone = False
        except ProcessLookupError:
            pass
    return [("a stopped run removes its temp dirs and stops the Simulator",
             os.path.exists(pid_file) and code != 0 and os.listdir(tmp) == [] and stub_gone),
            ("a stopped --record run writes no golden", not os.path.exists(
                os.path.join(suite, "golden", "mac", "pass.txt")))]


def live_pid(pid_file):
    """Whether pid_file names a running process."""
    try:
        with open(pid_file, encoding="utf-8") as f:
            os.kill(int(f.read()), 0)
        return True
    except (OSError, ValueError):
        return False


def stub_app(work):
    """The stub inside an .app, as --background needs."""
    app = os.path.join(work, "Stub.app")
    os.makedirs(os.path.join(app, "Contents", "MacOS"))
    shutil.copy(STUB, os.path.join(app, "Contents", "MacOS", "Stub"))
    plist = os.path.join(app, "Contents", "Info.plist")
    run_tool(["plutil", "-create", "xml1", plist], "cannot make the stub app")
    for key, value in (("CFBundleExecutable", "Stub"), ("CFBundleIdentifier", "com.example.lua-api-suite.stub")):
        run_tool(["plutil", "-insert", key, "-string", value, plist], "cannot make the stub app")
    return app


def check_background(work):
    if sys.platform != "darwin":
        return [("--background (macOS only): untested by this suite", False)]
    suite = selftest_suite(work, "background")
    app = stub_app(work)
    binary = os.path.join(app, "Contents", "MacOS", "Stub")
    plist = os.path.join(app, "Contents", "Info.plist")
    with open(plist, "rb") as f:
        original = f.read()
    code, results = run_suite(binary, "mac", ["background"], background=True, suite_dir=suite,
                              alarm=SELFTEST_ALARM)
    executables = [p for r in results for p in info_values(r, "executable")]
    with open(plist, "rb") as f:
        unchanged = f.read() == original
    checks = [("--background runs an LSUIElement copy and leaves the app alone",
               code == 0 and unchanged and len(executables) == 1
               and not executables[0].startswith(app + os.sep) and not os.path.exists(executables[0]))]
    try:
        run_suite(STUB, "mac", ["background"], background=True, suite_dir=suite, alarm=SELFTEST_ALARM)
        checks.append(("--background on a binary outside an .app cannot check", False))
    except SuiteError:
        checks.append(("--background on a binary outside an .app cannot check", True))
    os.chmod(plist, 0)
    try:
        run_suite(binary, "mac", ["background"], background=True, suite_dir=suite, alarm=SELFTEST_ALARM)
        failed_copy = False
    except SuiteError:
        failed_copy = True
    finally:
        os.chmod(plist, 0o644)
    checks.append(("a failed --background copy cannot check, with no fallback", failed_copy))
    return checks


SELFTEST_CHECKS = [check_normal_run, check_record_run, check_lost_case, check_untested_only, check_parallel_runs,
                   check_missing_simulator, check_killed_run, check_background]


def selftest():
    work = tempfile.mkdtemp(prefix="lua-api-suite-selftest-")
    results = []
    try:
        for check in SELFTEST_CHECKS:
            print(f"lua-api-suite selftest: {check.__name__}", flush=True)
            results.extend(check(work))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    failures = 0
    for title, ok in results:
        print(f"{'ok  ' if ok else 'FAIL'} {title}")
        failures += not ok
    print(f"lua-api-suite selftest: {failures} failed")
    return 1 if failures else 0


# ---------------------------------------------------------------- main

def stop(signum, _frame):
    """Turn a stop signal into an exit that runs every finally block (temp dirs, the Simulator, the server)."""
    raise SystemExit(128 + signum)


def main(argv):
    parser = argparse.ArgumentParser(prog="lua-api-suite", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)
    run = modes.add_parser("run")
    run.add_argument("--simulator", required=True, help="the Corona Simulator binary (<app>/Contents/MacOS/...)")
    run.add_argument("--platform", choices=PLATFORMS, default="mac")
    run.add_argument("--record", action="store_true", help="write the golden files of the PASS-shaped cases")
    run.add_argument("--background", action="store_true", help="run an LSUIElement copy of the Simulator's .app")
    run.add_argument("--suite-dir", default=SUITE_DIR, help="the folder holding harness.lua, cases/ and golden/")
    run.add_argument("--alarm", type=int, default=ALARM_SECONDS, help="seconds before a case is a HANG")
    run.add_argument("cases", nargs="*", help="the cases to run (default: all)")
    modes.add_parser("selftest")
    args = parser.parse_args(argv)
    for signum in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, stop)
    if args.mode == "selftest":
        return selftest()
    code, _results = run_suite(os.path.abspath(args.simulator), args.platform, args.cases, args.record,
                               args.background, os.path.abspath(args.suite_dir), args.alarm)
    return code


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SuiteError as e:
        print(f"lua-api-suite: cannot check: {e}", file=sys.stderr)
        sys.exit(2)
