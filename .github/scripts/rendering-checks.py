#!/usr/bin/env python3
"""rendering-checks: run by hand; each command checks one rendering problem and can fail on an unfixed build.

Commands:

    capture <Simulator binary> [--passes N] [--background]
                    run .github/rendering-checks/capture once per pass (5 by default) in the Mac Simulator; the
                    project makes 200 screen and bounds captures, one per timer tick. A pass needs exit 0, the
                    DONE line and no new crash report of the binary in ~/Library/Logs/DiagnosticReports.
                    The Simulator always runs as a copy of its .app with its own bundle id (so its own saved
                    preferences), signed ad hoc, removed at the end; the original .app is never run.
                    --background also marks the copy LSUIElement (no Dock icon, never the front app at launch).
    selftest        check the runner against a stub simulator (selftest/); needs no Simulator.

Output: one line per result, then a summary line.

Exit: 0 every result passed; 1 one failed (or a selftest expectation was wrong); 2 cannot check (no binary,
a binary outside an .app, a failed copy or signature of the .app).
"""

import argparse
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
CHECKS_DIR = os.path.join(SCRIPTS, "..", "rendering-checks")
CAPTURE_PROJECT = os.path.join(CHECKS_DIR, "capture")
CAPTURES = 200
PASSES = 5
ALARM_SECONDS = 60
# How long after the alarm the runner kills a Simulator that ignored SIGALRM.
ALARM_GRACE_SECONDS = 15
# macOS writes a crash report a moment after the process ends.
REPORT_WAIT_SECONDS = 3
SIMULATOR_ARGS = ["-ApplePersistenceIgnoreState", "YES", "-no-console", "YES", "-allowLuaExit", "YES"]
COPY_BUNDLE_ID = "com.example.rendering-checks.simulator"
CRASH_REPORTS = os.path.join("~", "Library", "Logs", "DiagnosticReports")
SANDBOX_ROOT = os.path.join("~", "Library", "Application Support", "Corona Simulator")
SANDBOX_PREFIX = "Project sandbox folder:"


class CheckError(Exception):
    pass


# ---------------------------------------------------------------- the app copy

def run_tool(command, message):
    try:
        done = subprocess.run(command, capture_output=True, text=True)
    except OSError as e:
        raise CheckError(f"{message}: {e}")
    if done.returncode != 0:
        raise CheckError(f"{message}: {(done.stderr or done.stdout).strip()}")


def app_of(binary):
    """The .app holding <name>.app/Contents/MacOS/<binary>, after resolving links."""
    binary = os.path.realpath(binary)
    macos = os.path.dirname(binary)
    contents = os.path.dirname(macos)
    app = os.path.dirname(contents)
    if os.path.basename(macos) != "MacOS" or os.path.basename(contents) != "Contents" or not app.endswith(".app"):
        raise CheckError(f"the binary is not inside an .app (<name>.app/Contents/MacOS/<binary>): {binary}")
    return app


def app_copy(binary, work, background):
    """Clone the .app holding the binary into work, give it its own bundle id, mark it LSUIElement when
    background is set and sign it ad hoc; return the clone's binary. Any failure is a CheckError: there is no
    fallback to the original."""
    if sys.platform != "darwin":
        raise CheckError("the Simulator copy runs on macOS only")
    app = app_of(binary)
    clone = os.path.join(work, "app", os.path.basename(app))
    os.makedirs(os.path.dirname(clone))
    if subprocess.run(["cp", "-Rc", app, clone], capture_output=True).returncode != 0:
        shutil.rmtree(clone, ignore_errors=True)
        run_tool(["cp", "-R", app, clone], "cannot copy the app")
    plist = os.path.join(clone, "Contents", "Info.plist")
    run_tool(["plutil", "-replace", "CFBundleIdentifier", "-string", COPY_BUNDLE_ID, plist],
             "cannot rename the app copy")
    if background:
        run_tool(["plutil", "-replace", "LSUIElement", "-bool", "YES", plist], "cannot mark the app copy LSUIElement")
    run_tool(["codesign", "-f", "-s", "-", "--deep", clone], "cannot sign the app copy")
    run_tool(["codesign", "-v", clone], "the app copy's signature does not verify")
    return os.path.join(clone, "Contents", "MacOS", os.path.basename(os.path.realpath(binary)))


# ---------------------------------------------------------------- the Simulator process

def launch(binary, project, alarm):
    """Run one Simulator process under the alarm; return (exit code, output, killed by the runner's backstop)."""
    command = ["perl", "-e", "alarm shift; exec @ARGV or exit 127", str(alarm), binary,
               *SIMULATOR_ARGS, "-project", os.path.join(project, "main.lua")]
    process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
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


def remove_sandboxes(output):
    """The Simulator makes a sandbox folder per project path; the run's project path is new, so drop it."""
    root = os.path.realpath(os.path.expanduser(SANDBOX_ROOT))
    for line in output.splitlines():
        line = line.strip()
        if not line.startswith(SANDBOX_PREFIX):
            continue
        path = os.path.realpath(os.path.expanduser(line[len(SANDBOX_PREFIX):].strip()))
        if os.path.dirname(path) == root and os.path.basename(path).startswith("capture-"):
            shutil.rmtree(path, ignore_errors=True)


def crash_reports(folder, name):
    try:
        return {f for f in os.listdir(folder) if f.startswith(name) and f.endswith(".ips")}
    except FileNotFoundError:
        return set()


def signal_of(code):
    if code < 0:
        return -code
    if code > 128:
        return code - 128
    return None


def exit_outcome(code, output, killed):
    """The pass's outcome from the process alone: the app exits 0 on SIGTERM, so exit 0 needs the DONE line too."""
    sig = signal_of(code)
    if killed or sig == signal.SIGALRM:
        return "HANG", "the alarm fired"
    if sig:
        return "CRASH", f"signal {sig}"
    if code != 0:
        return "FAIL", f"exit {code}"
    if f"DONE {CAPTURES}" not in output.splitlines():
        return "FAIL", "no DONE line"
    return "PASS", ""


def capture_pass(binary, project, alarm, reports, report_wait):
    name = os.path.basename(binary)
    before = crash_reports(reports, name)
    started = time.monotonic()
    code, output, killed = launch(binary, project, alarm)
    seconds = time.monotonic() - started
    remove_sandboxes(output)
    outcome, reason = exit_outcome(code, output, killed)
    if outcome == "PASS":
        time.sleep(report_wait)
    new = sorted(crash_reports(reports, name) - before)
    if new:
        outcome, reason = "CRASH", ", ".join(filter(None, [reason, "crash report " + ", ".join(new)]))
    return outcome, reason, seconds


def run_capture(simulator, passes=PASSES, background=False, alarm=ALARM_SECONDS, reports=CRASH_REPORTS,
                report_wait=REPORT_WAIT_SECONDS, project=CAPTURE_PROJECT):
    """Run the capture project once per pass; return the exit code. Every temporary file goes in one temp dir."""
    if not (os.path.isfile(simulator) and os.access(simulator, os.X_OK)):
        raise CheckError(f"no Simulator binary at {simulator}")
    if passes < 1:
        raise CheckError("--passes must be at least 1")
    reports = os.path.expanduser(reports)
    work = tempfile.mkdtemp(prefix="rendering-checks-")
    try:
        binary = app_copy(simulator, work, background)
        copy = os.path.join(work, "capture")
        shutil.copytree(project, copy)
        outcomes = []
        for n in range(1, passes + 1):
            outcome, reason, seconds = capture_pass(binary, copy, alarm, reports, report_wait)
            outcomes.append(outcome)
            suffix = f": {reason}" if reason else ""
            print(f"rendering-checks capture: {outcome} pass {n}/{passes} ({seconds:.1f} s){suffix}", flush=True)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    failed = sum(o != "PASS" for o in outcomes)
    print(f"rendering-checks capture: {passes - failed} of {passes} passes passed", flush=True)
    return 1 if failed else 0


# ---------------------------------------------------------------- selftest

SELFTEST_DIR = os.path.join(CHECKS_DIR, "selftest")
STUB = os.path.join(SELFTEST_DIR, "stub-simulator.py")
SELFTEST_ALARM = 2
# The stub's behaviour (RENDERING_CHECKS_STUB) and the exit code run_capture must return for it.
SELFTEST_MODES = {"pass": 0, "crash": 1, "report": 1, "nodone": 1, "lookalike": 1, "fail": 1, "hang": 1}


def stub_app(work):
    """The stub inside an .app, as the copy needs."""
    app = os.path.join(work, "Stub.app")
    os.makedirs(os.path.join(app, "Contents", "MacOS"))
    shutil.copy(STUB, os.path.join(app, "Contents", "MacOS", "Stub"))
    plist = os.path.join(app, "Contents", "Info.plist")
    run_tool(["plutil", "-create", "xml1", plist], "cannot make the stub app")
    for key, value in (("CFBundleExecutable", "Stub"), ("CFBundleIdentifier", "com.example.rendering-checks.stub")):
        run_tool(["plutil", "-insert", key, "-string", value, plist], "cannot make the stub app")
    return app


def stub_run(work, mode, binary, background=True, passes=1):
    """Run the stub in a mode; return (exit code or "cannot check", what the stub recorded)."""
    record = os.path.join(work, "record")
    reports = os.path.join(work, "reports")
    os.makedirs(reports, exist_ok=True)
    if os.path.exists(record):
        os.unlink(record)
    os.environ.update(RENDERING_CHECKS_STUB=mode, RENDERING_CHECKS_STUB_RECORD=record,
                      RENDERING_CHECKS_STUB_REPORTS=reports)
    try:
        code = run_capture(binary, passes, background, SELFTEST_ALARM, reports, 0.2)
    except CheckError:
        code = "cannot check"
    lines = []
    if os.path.exists(record):
        with open(record) as f:
            lines = f.read().splitlines()
    return code, lines


def check_modes(work, binary):
    return [(f"a stub run in mode {mode} exits {expected}", stub_run(work, mode, binary)[0] == expected)
            for mode, expected in SELFTEST_MODES.items()]


def check_copy(work, binary, app):
    plist = os.path.join(app, "Contents", "Info.plist")
    with open(plist, "rb") as f:
        original = f.read()
    code, lines = stub_run(work, "pass", binary, passes=2)
    with open(plist, "rb") as f:
        unchanged = f.read() == original
    ran = [line.split(" ", 1)[1] for line in lines if line.startswith("executable ")]
    copies = ran and all(not p.startswith(app + os.sep) and not os.path.exists(p) for p in ran)
    checks = [("two passes run a removed copy, never the original app, and leave the app alone",
               code == 0 and unchanged and len(ran) == 2 and copies)]
    checks.append(("--background marks the copy LSUIElement with its own bundle id",
                   f"bundle {COPY_BUNDLE_ID}" in lines and "uielement True" in lines))
    _, lines = stub_run(work, "pass", binary, background=False)
    checks.append(("without --background the copy has its own bundle id and no LSUIElement",
                   f"bundle {COPY_BUNDLE_ID}" in lines and "uielement None" in lines))
    return checks


def check_link_to_binary(work, binary):
    link = os.path.join(work, "simulator-link")
    os.symlink(binary, link)
    return [("a link to the binary resolves to its .app", stub_run(work, "pass", link)[0] == 0)]


def check_cannot_check(work, binary, app):
    checks = []
    code, lines = stub_run(work, "pass", STUB)
    checks.append(("a binary outside an .app cannot check, and nothing runs", code == "cannot check" and not lines))
    code, lines = stub_run(work, "pass", os.path.join(work, "missing", "Simulator"))
    checks.append(("a missing binary cannot check", code == "cannot check" and not lines))
    plist = os.path.join(app, "Contents", "Info.plist")
    os.chmod(plist, 0)
    try:
        code, lines = stub_run(work, "pass", binary)
    finally:
        os.chmod(plist, 0o644)
    checks.append(("an unreadable Info.plist cannot check, with no fallback to the original",
                   code == "cannot check" and not lines))
    path = os.environ["PATH"]
    os.environ["PATH"] = os.path.join(SELFTEST_DIR, "failing-tools") + os.pathsep + path
    try:
        code, lines = stub_run(work, "pass", binary)
    finally:
        os.environ["PATH"] = path
    checks.append(("a failed signature cannot check, with no fallback to the original",
                   code == "cannot check" and not lines))
    return checks


def selftest():
    if sys.platform != "darwin":
        print("rendering-checks selftest: untested by this suite (the Simulator copy runs on macOS only)")
        return 2
    work = tempfile.mkdtemp(prefix="rendering-checks-selftest-")
    try:
        app = stub_app(work)
        binary = os.path.join(app, "Contents", "MacOS", "Stub")
        results = (check_modes(work, binary) + check_copy(work, binary, app) + check_link_to_binary(work, binary)
                   + check_cannot_check(work, binary, app))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    failures = 0
    for title, ok in results:
        print(f"rendering-checks selftest: {'ok  ' if ok else 'FAIL'} {title}")
        failures += not ok
    print(f"rendering-checks selftest: {failures} failed")
    return 1 if failures else 0


# ---------------------------------------------------------------- main

def stop(signum, _frame):
    """Turn a stop signal into an exit that runs every finally block (the temp dir, the Simulator)."""
    raise SystemExit(128 + signum)


def main(argv):
    parser = argparse.ArgumentParser(prog="rendering-checks", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    capture = commands.add_parser("capture")
    capture.add_argument("simulator", help="the Corona Simulator binary (<app>/Contents/MacOS/...)")
    capture.add_argument("--passes", type=int, default=PASSES)
    capture.add_argument("--background", action="store_true", help="mark the Simulator copy LSUIElement")
    commands.add_parser("selftest")
    args = parser.parse_args(argv)
    for signum in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, stop)
    if args.command == "selftest":
        return selftest()
    return run_capture(os.path.abspath(args.simulator), args.passes, args.background)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except CheckError as e:
        print(f"rendering-checks: cannot check: {e}", file=sys.stderr)
        sys.exit(2)
