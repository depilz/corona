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
    lifecycle <template.app> [--scenarios 1,...,10] [--runtime ID] [--device-type ID] [--logs DIR]
                    run .github/rendering-checks/lifecycle in a template built for the iOS Simulator, one new
                    device per scenario (created and deleted here), with the present counter injected; judge
                    each scenario's log: no present while the app is in the background or its runtime is
                    suspended, and Lua frames running again on return.
    lifecycle --judge SCENARIO LOG
                    judge a saved log (scenario 8: its screenshot, with its log beside it); needs no device.
    link <template folder> ...
                    relink each built iOS template (a folder holding template.app and libtemplate/libtemplate.a)
                    with the tree's own tools/buildsys-ios/libtemplate Builder.lua and Defaults.lua and no
                    plugins, as the packager does for an app with a plugin; an -angle output must load no GLKit
                    and have no undefined GLK symbol, a normal output must still load GLKit.
    selftest        check the runner against a stub simulator and the judge against made-up logs (selftest/);
                    needs no Simulator.

Output: one line per result, then a summary line.

Exit: 0 every result passed; 1 one failed (or a selftest expectation was wrong); 2 cannot check (no binary,
a binary outside an .app, a failed copy or signature of the .app, a failed simctl step, a log that cannot be
judged, a template folder that cannot be relinked).
"""

import argparse
import os
import re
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
    return done.stdout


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


# ---------------------------------------------------------------- lifecycle: judging a probe log

LIFECYCLE_DIR = os.path.join(CHECKS_DIR, "lifecycle")
PROBE_LINE = re.compile(r"PROBE \d+ t=(?P<t>\d+(?:\.\d+)?) pid=\d+ state=\w+ scene=-?\d+ (?P<event>.*)$")
TOTALS = re.compile(r"TOTALS\((?P<why>[^)]*)\) present A=(?P<a>\d+) I=(?P<i>\d+) B=(?P<b>\d+) "
                    r"display A=\d+ I=\d+ B=\d+(?: lua (?P<lua>.*))?$")
LUA_STATE = re.compile(r"frame=(\d+) suspend=(\d+) resume=(\d+)$")
LAUNCHED = "UISceneWillConnectNotification"
ACTIVE = "UIApplicationDidBecomeActiveNotification"
RESIGNED = "UIApplicationWillResignActiveNotification"
BACKGROUND = "UIApplicationDidEnterBackgroundNotification"
FOREGROUND = "UIApplicationWillEnterForegroundNotification"
# Lua frames a running scene reaches in the few seconds a scenario waits; the template runs at 30 fps.
MIN_FRAMES = 30
RETURN_SECONDS = 2
HOME_CYCLES = 3


class Sample:
    """One TOTALS line: the presents so far (all states), the Lua frame and suspend/resume counts when reported,
    and the label of what it was written for (a notification name, a command result, tick)."""

    def __init__(self, t, label, presents, lua):
        self.t, self.label, self.presents, self.lua = t, label, presents, lua


class ProbeLog:
    """The lines of the last process in a probe log (after its last "loaded" line). Lines that do not parse, and a
    last line with no line end (the log was cut inside it), are left out."""

    def __init__(self, text):
        self.processes = 0
        self.hooks_missing = False
        self.metalangle = False
        self.samples = []
        last_note = None
        for line in text[:text.rfind("\n") + 1].splitlines():
            match = PROBE_LINE.match(line.strip())
            if not match:
                continue
            t, event = float(match["t"]), match["event"]
            if event == "loaded":
                self.processes += 1
                self.hooks_missing, self.samples, last_note = False, [], None
            self.hooks_missing |= event == "MISSING present"
            self.metalangle |= event == "hooked -[MGLLayer present]"
            if event.startswith("NOTE "):
                last_note = event[len("NOTE "):]
            totals = TOTALS.match(event)
            if totals:
                label = last_note if totals["why"] == "note" else totals["why"]
                lua = LUA_STATE.match(totals["lua"] or "")
                presents = int(totals["a"]) + int(totals["i"]) + int(totals["b"])
                self.samples.append(Sample(t, label, presents, tuple(map(int, lua.groups())) if lua else None))

    def indexes(self, label):
        return [n for n, s in enumerate(self.samples) if s.label == label]

    def next_index(self, label, after):
        return next((n for n in self.indexes(label) if n > after), None)

    def returns(self):
        """The enter-foreground samples that follow a background; a launch also enters the foreground."""
        away = self.next_index(BACKGROUND, -1)
        return [] if away is None else [n for n in self.indexes(FOREGROUND) if n > away]

    def has_lua(self):
        return any(s.lua for s in self.samples)

    def frame_at(self, index):
        """The last Lua frame reported at or before the sample."""
        return next((s.lua[0] for s in reversed(self.samples[:index + 1]) if s.lua), None)


PASS, FAIL, UNKNOWN = "PASS", "FAIL", "UNKNOWN"


def check_presents_while_away(log, start, end=None, provocation=None):
    """0 presents from each start notification to the next end notification (or the end of the log). When a
    provocation is named (a sample label), it must have happened in at least one such window."""
    windows = []
    for first in log.indexes(start):
        last = log.next_index(end, first) if end else None
        windows.append((first, len(log.samples) - 1 if last is None else last))
    if not windows:
        return UNKNOWN, f"no {start} in the log"

    def provoked(first, last):
        n = log.next_index(provocation, first)
        return n is not None and n <= last

    if provocation and not any(provoked(first, last) for first, last in windows):
        return UNKNOWN, f"no {provocation} result in that window"
    count = sum(log.samples[b].presents - log.samples[a].presents for a, b in windows)
    until = f"the next {end} or the end of the log" if end else "the end of the log"
    return (PASS if count == 0 else FAIL), f"{count} presents from {start} to {until}"


def check_frames_return(log, within=None):
    """After each enter-foreground, the Lua frame count grows again (within the given seconds when set)."""
    if not log.has_lua():
        return UNKNOWN, "the log has no Lua report"
    returns = log.returns()
    if not returns:
        return UNKNOWN, f"no {FOREGROUND} after a background in the log"
    stalled = 0
    for n in returns:
        start, frame = log.samples[n].t, log.frame_at(n)
        if frame is None:
            return UNKNOWN, f"no Lua frame reported by the {FOREGROUND} at t={start:.3f}"
        limit = start + within if within else float("inf")
        later = [s for s in log.samples[n + 1:] if s.lua and s.t <= limit]
        stalled += not any(s.lua[0] > frame for s in later)
    when = f" within {within} s" if within else ""
    advanced = len(returns) - stalled
    return (PASS if stalled == 0 else FAIL), f"Lua frames advanced{when} after {advanced} of {len(returns)} returns"


def check_frames_run(log):
    if not log.has_lua():
        return UNKNOWN, "the log has no Lua report"
    frame = log.frame_at(len(log.samples) - 1)
    return (PASS if frame >= MIN_FRAMES else FAIL), f"Lua reached frame {frame} (needs {MIN_FRAMES})"


def check_launch_presents(log):
    n = log.next_index(LAUNCHED, -1)
    if n is None:
        return UNKNOWN, f"no {LAUNCHED} in the log"
    count = log.samples[n].presents
    return (PASS if count == 1 else FAIL), f"{count} presents before the scene connected (exactly 1, the first frame)"


def check_same_process(log):
    if log.processes > 1:
        return FAIL, f"{log.processes} processes: the app was launched again"
    cycles = len(log.returns())
    if cycles != HOME_CYCLES:
        return UNKNOWN, f"{cycles} returns in the log, the scenario makes {HOME_CYCLES}"
    return PASS, "one process for every return"


def check_never_active(log):
    """Scenario precondition: the process never became active before going to the background."""
    away = log.next_index(BACKGROUND, -1)
    if away is None:
        return UNKNOWN, f"no {BACKGROUND} in the log"
    if log.next_index(ACTIVE, -1) is not None and log.next_index(ACTIVE, -1) < away:
        return UNKNOWN, "the app became active before the background: the alert was not up since launch"
    return PASS, "never active before the background"


def check_alert_stayed_up(log):
    """Scenario 8's precondition: under an alert that is up since launch, the process never becomes active."""
    if log.next_index(ACTIVE, -1) is not None:
        return UNKNOWN, "the app became active: the alert was not up"
    return PASS, "never active: the alert was up"


def check_one_suspend_and_resume(log):
    if not log.has_lua():
        return UNKNOWN, "the log has no Lua report"
    last = next(s.lua for s in reversed(log.samples) if s.lua)
    ok = last[1] == 1 and last[2] == 1
    return (PASS if ok else FAIL), f"Lua got {last[1]} suspend and {last[2]} resume events (1 and 1)"


def check_suspended_presents(log):
    """Scenario 7: an alert while running, then a controller; nothing presents after resign-active."""
    resigned = log.next_index(RESIGNED, -1)
    if resigned is not None and log.next_index(ACTIVE, resigned) is not None:
        return UNKNOWN, "the app became active again: the alert did not stay up"
    return check_presents_while_away(log, RESIGNED, provocation="after vc")


def check_covered_frames(log):
    """Scenario 10: a full-screen controller covers the scene; home and back. Lua frames stay still until the
    controller goes, then run. The suspend event writes the exact frame, so any later frame is a new one."""
    if log.metalangle:
        return UNKNOWN, "normal template only: MetalANGLE runs a covered scene on return, with or without the fix"
    if not log.has_lua():
        return UNKNOWN, "the log has no Lua report"
    covered = log.next_index("after cover", -1)
    away = None if covered is None else log.next_index(BACKGROUND, covered)
    back = None if away is None else log.next_index(ACTIVE, away)
    uncovered = None if back is None else log.next_index("after uncover", back)
    if uncovered is None:
        return UNKNOWN, "the log lacks a step: covered, background, active again, uncovered"
    start, end, last = (log.frame_at(n) for n in (away, uncovered - 1, len(log.samples) - 1))
    if start is None:
        return UNKNOWN, f"no Lua frame reported by the {BACKGROUND}"
    text = f"Lua frames advanced {end - start} while covered (0) and {last - end} once uncovered (needs {MIN_FRAMES})"
    return (PASS if end == start and last - end >= MIN_FRAMES else FAIL), text


LIFECYCLE_SCENARIOS = {
    1: ("cold launch, no splash", [check_launch_presents, check_frames_run]),
    2: ("cold launch, default splash", [check_launch_presents, check_frames_run]),
    3: ("home for 10 s and back, 3 times",
        [lambda log: check_presents_while_away(log, BACKGROUND, FOREGROUND),
         lambda log: check_frames_return(log, RETURN_SECONDS), check_same_process]),
    4: ("in background: -display",
        [lambda log: check_presents_while_away(log, BACKGROUND, FOREGROUND, "after display")]),
    5: ("in background: a view controller, then back",
        [lambda log: check_presents_while_away(log, BACKGROUND, FOREGROUND, "after vc"), check_frames_return]),
    6: ("alert since launch, home and back",
        [check_never_active, lambda log: check_presents_while_away(log, BACKGROUND, FOREGROUND),
         check_one_suspend_and_resume, check_frames_return]),
    7: ("alert while running, then a view controller", [check_suspended_presents]),
    8: ("splash and an alert at launch: the scene behind the alert", [check_alert_stayed_up]),
    9: ("splash and an alert at launch, home before the splash ends, back after 10 s",
         [check_never_active, lambda log: check_presents_while_away(log, BACKGROUND, FOREGROUND), check_frames_return]),
    10: ("a full-screen controller up, home and back, then dismissed", [check_covered_frames]),
}


def judge_log(scenario, text):
    """[(status, text)] for one scenario's probe log; no device needed."""
    log = ProbeLog(text)
    if not log.samples:
        return [(UNKNOWN, "no probe totals in the log")]
    if log.hooks_missing:
        return [(UNKNOWN, "the probe found no present to count")]
    results = [check(log) for check in LIFECYCLE_SCENARIOS[scenario][1]]
    # Every scenario ends with this command, so a log without it stops early: what it lacks may be the failure.
    if not log.indexes("cmd"):
        results.append((UNKNOWN, "no closing totals: the log is cut or the app died"))
    return results


# The Lua project's fill colour, (0.9, 0.4, 0.1); under an alert's dimming it stays red over green over blue.
SCENE_SHARE = 0.2


def scene_share(bmp):
    """The share of pixels of a 24- or 32-bit BMP (as sips writes it) that have the scene's hue."""
    offset = int.from_bytes(bmp[10:14], "little")
    width = int.from_bytes(bmp[18:22], "little", signed=True)
    height = abs(int.from_bytes(bmp[22:26], "little", signed=True))
    depth = int.from_bytes(bmp[28:30], "little") // 8
    if depth not in (3, 4) or width <= 0 or height <= 0:
        raise CheckError(f"unexpected bitmap: {depth * 8} bits, {width}x{height}")
    row = (width * depth + 3) // 4 * 4
    seen = scene = 0
    for y in range(0, height, 4):
        for x in range(0, width, 4):
            b, g, r = bmp[offset + y * row + x * depth: offset + y * row + x * depth + 3]
            seen += 1
            scene += r >= 60 and r > g + 25 and g > b
    return scene / seen


def judge_screenshot(png):
    """Scenario 8: the scene, not black, fills a fair share of the screenshot taken behind the alert."""
    with tempfile.TemporaryDirectory(prefix="rendering-checks-shot-") as work:
        bmp = os.path.join(work, "shot.bmp")
        run_tool(["sips", "-s", "format", "bmp", png, "--out", bmp], "cannot read the screenshot")
        with open(bmp, "rb") as f:
            share = scene_share(f.read())
    status = PASS if share >= SCENE_SHARE else FAIL
    return [(status, f"{share:.0%} of the screenshot shows the scene (at least {SCENE_SHARE:.0%})")]


def judge_alert_launch(png, log):
    """Scenario 8: the screenshot, and the log for whether the alert was up at all; the screenshot cannot tell."""
    try:
        with open(log, encoding="utf-8", errors="replace") as f:
            results = judge_log(8, f.read())
    except OSError as e:
        results = [(UNKNOWN, f"no log to tell whether the alert was up: {e}")]
    return judge_screenshot(png) + results


def scenario_outcome(results):
    statuses = {status for status, _ in results}
    return FAIL if FAIL in statuses else UNKNOWN if UNKNOWN in statuses else PASS


def print_scenario(scenario, results):
    outcome = scenario_outcome(results)
    print(f"rendering-checks lifecycle: {outcome} scenario {scenario} ({LIFECYCLE_SCENARIOS[scenario][0]})", flush=True)
    for status, text in results:
        print(f"rendering-checks lifecycle:   {status} {text}", flush=True)
    return outcome


def lifecycle_exit(outcomes):
    """0 when every scenario passed, 1 when one failed, 2 when one could not be judged and none failed."""
    passed = outcomes.count(PASS)
    print(f"rendering-checks lifecycle: {passed} of {len(outcomes)} scenarios passed", flush=True)
    if FAIL in outcomes:
        return 1
    return 2 if UNKNOWN in outcomes else 0


def judge_file(scenario, path):
    if scenario not in LIFECYCLE_SCENARIOS:
        raise CheckError(f"no scenario {scenario}")
    if scenario == 8:
        results = judge_alert_launch(path, os.path.splitext(path)[0] + ".log")
    else:
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                text = f.read()
        except OSError as e:
            raise CheckError(f"cannot read the log: {e}")
        results = judge_log(scenario, text)
    return lifecycle_exit([print_scenario(scenario, results)])


# ---------------------------------------------------------------- lifecycle: driving the iOS Simulator

LIFECYCLE_BUNDLE_ID = "com.example.rendering-checks.lifecycle"
DEVICE_NAME = "rendering-checks-lifecycle"
DEVICE_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
REPO = os.path.join(SCRIPTS, "..", "..")
SPLASH = os.path.join(REPO, "platform", "iphone", "_CoronaSplashScreen.png")
AWAY_APP = "com.apple.Preferences"
SPLASH_SCENARIOS = {2, 8, 9}
ALERT_SCENARIOS = {6, 8, 9}
# Seconds to let the app settle after a launch, a command or a move between foreground and background.
LAUNCH_WAIT, STEP_WAIT, AWAY_WAIT, BACK_WAIT = 8, 4, 10, 6


def simctl(*args, env=None):
    try:
        done = subprocess.run(["xcrun", "simctl", *args], capture_output=True, text=True, env=env)
    except OSError as e:
        raise CheckError(f"cannot run simctl: {e}")
    if done.returncode != 0:
        raise CheckError(f"simctl {args[0]} failed: {(done.stderr or done.stdout).strip()}")
    return done.stdout.strip()


def build_probe(work):
    dylib = os.path.join(work, "probe.dylib")
    run_tool(["xcrun", "--sdk", "iphonesimulator", "clang", "-arch", "arm64", "-mios-simulator-version-min=15.0",
              "-fobjc-arc", "-dynamiclib", os.path.join(LIFECYCLE_DIR, "probe.m"), "-o", dylib,
              "-framework", "UIKit", "-framework", "Foundation", "-framework", "QuartzCore",
              "-framework", "UserNotifications"], "cannot build the present counter")
    return dylib


def build_archive(work):
    """The lifecycle project as the template's resource.corona-archive, with the tree's own luac and car."""
    tools = os.path.join(REPO, "bin", "mac")
    shutil.copy(os.path.join(LIFECYCLE_DIR, "main.lua"), work)
    run_tool([os.path.join(tools, "luac"), "-s", "-o", os.path.join(work, "main.lu"), os.path.join(work, "main.lua")],
             "cannot compile the lifecycle project")
    archive = os.path.join(work, "resource.corona-archive")
    done = subprocess.run([os.path.join(tools, "car"), archive, "main.lu"], cwd=work, capture_output=True, text=True)
    if done.returncode != 0 or not os.path.isfile(archive):
        raise CheckError(f"cannot archive the lifecycle project: {(done.stderr or done.stdout).strip()}")
    return archive


def prepare_app(template, work, archive, splash):
    """A copy of the template with the project, its own bundle id, the splash screen or none, signed ad hoc."""
    app = os.path.join(work, "splash" if splash else "plain", "lifecycle.app")
    os.makedirs(os.path.dirname(app))
    run_tool(["cp", "-R", template, app], "cannot copy the template")
    shutil.copy(archive, app)
    run_tool(["plutil", "-replace", "CFBundleIdentifier", "-string", LIFECYCLE_BUNDLE_ID,
              os.path.join(app, "Info.plist")], "cannot rename the template copy")
    splash_file = os.path.join(app, os.path.basename(SPLASH))
    if splash and not os.path.exists(splash_file):
        shutil.copy(SPLASH, splash_file)
    if not splash and os.path.exists(splash_file):
        os.unlink(splash_file)
    run_tool(["codesign", "-f", "-s", "-", "--deep", app], "cannot sign the template copy")
    run_tool(["codesign", "-v", app], "the template copy's signature does not verify")
    return app


class Session:
    """One scenario on its own new Simulator device, deleted at the end: alerts survive a reinstall, so no
    device is reused."""

    def __init__(self, app, dylib, runtime, device_type):
        self.app, self.runtime, self.device_type = app, runtime, device_type
        self.env = dict(os.environ, SIMCTL_CHILD_DYLD_INSERT_LIBRARIES=dylib)
        self.udid = None

    def __enter__(self):
        self.udid = simctl("create", DEVICE_NAME, self.device_type, self.runtime)
        try:
            simctl("boot", self.udid)
            simctl("bootstatus", self.udid, "-b")
        except CheckError:
            self.__exit__()
            raise
        return self

    def __exit__(self, *_):
        for args in (("shutdown", self.udid), ("delete", self.udid)):
            subprocess.run(["xcrun", "simctl", *args], capture_output=True)

    def launch(self, install=True, wait=LAUNCH_WAIT):
        if install:
            simctl("install", self.udid, self.app)
        simctl("launch", self.udid, LIFECYCLE_BUNDLE_ID, env=self.env)
        time.sleep(wait)

    def post(self, command, wait=STEP_WAIT):
        simctl("spawn", self.udid, "notifyutil", "-p", command)
        time.sleep(wait)

    def away(self, wait=AWAY_WAIT):
        simctl("launch", self.udid, AWAY_APP)
        time.sleep(wait)

    def back(self, wait=BACK_WAIT):
        simctl("launch", self.udid, LIFECYCLE_BUNDLE_ID, env=self.env)
        time.sleep(wait)

    def arm_alert(self):
        """Leave a notification permission alert up, so the next launch starts under it and never becomes active."""
        self.launch()
        self.post("probe.alert")
        simctl("terminate", self.udid, LIFECYCLE_BUNDLE_ID)
        time.sleep(STEP_WAIT)

    def save_log(self, path):
        container = simctl("get_app_container", self.udid, LIFECYCLE_BUNDLE_ID, "data")
        shutil.copy(os.path.join(container, "Documents", "probe.log"), path)

    def screenshot(self, path):
        simctl("io", self.udid, "screenshot", path)


def drive(scenario, s):
    """The steps of one scenario. Alert scenarios first leave the alert up, then launch under it."""
    if scenario in ALERT_SCENARIOS:
        s.arm_alert()
    s.launch(install=scenario not in ALERT_SCENARIOS, wait=1 if scenario == 9 else LAUNCH_WAIT)
    if scenario == 3:
        for _ in range(HOME_CYCLES):
            s.away()
            s.back()
    elif scenario == 4:
        s.away()
        s.post("probe.display")
    elif scenario == 5:
        s.away()
        s.post("probe.vc", BACK_WAIT)
        s.back()
    elif scenario in (6, 9):
        s.away()
        s.back()
    elif scenario == 7:
        s.post("probe.alert")
        s.post("probe.vc", BACK_WAIT)
    elif scenario == 10:
        s.post("probe.cover")
        s.away()
        s.back()
        s.post("probe.uncover")
    s.post("probe.totals")


def run_lifecycle(template, scenarios, runtime=RUNTIME, device_type=DEVICE_TYPE, logs=None):
    """Run each scenario on a new device and judge it; logs (and scenario 8's screenshot) stay in logs."""
    if not os.path.isfile(os.path.join(template, "Info.plist")):
        raise CheckError(f"no template app at {template}")
    unknown = sorted(set(scenarios) - set(LIFECYCLE_SCENARIOS))
    if unknown:
        raise CheckError(f"no scenario {', '.join(map(str, unknown))}")
    logs = logs or tempfile.mkdtemp(prefix="rendering-checks-lifecycle-")
    os.makedirs(logs, exist_ok=True)
    print(f"rendering-checks lifecycle: logs in {logs}", flush=True)
    work = tempfile.mkdtemp(prefix="rendering-checks-")
    try:
        dylib = build_probe(work)
        archive = build_archive(work)
        apps = {splash: prepare_app(template, work, archive, splash) for splash in (False, True)}
        outcomes = []
        for scenario in scenarios:
            with Session(apps[scenario in SPLASH_SCENARIOS], dylib, runtime, device_type) as s:
                drive(scenario, s)
                log = os.path.join(logs, f"scenario-{scenario}.log")
                s.save_log(log)
                if scenario == 8:
                    shot = os.path.join(logs, "scenario-8.png")
                    s.screenshot(shot)
                    results = judge_alert_launch(shot, log)
                else:
                    with open(log, encoding="utf-8", errors="replace") as f:
                        results = judge_log(scenario, f.read())
            outcomes.append(print_scenario(scenario, results))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    return lifecycle_exit(outcomes)


# ---------------------------------------------------------------- link: what a packaged iOS app loads

LIBTEMPLATE_DIR = os.path.join(REPO, "tools", "buildsys-ios", "libtemplate")
LUA = os.path.join(REPO, "bin", "mac", "lua")
# Relinks the app as the packager's buildExe does when the app has a plugin: Builder with a .build folder that
# holds only libtemplate, so no plugin adds a framework.
LINK_LUA = """
local app = os.getenv("LINK_APP")
local builder = require "Builder"
local status = builder:build{ dstDir = app, dstName = "template", dstPath = app .. "/template",
    librarySearchPaths = { app .. "/.build/libtemplate" }, pluginsDir = app .. "/.build",
    tmpDir = os.getenv("LINK_TMP"), sdkType = os.getenv("LINK_SDK") }
os.exit(status == 0 and 0 or 1)
"""
GLK_SYMBOL = re.compile(r"(^|[_$])GLK")


def loads_glkit(load_commands):
    return any("/GLKit.framework/" in line for line in load_commands.splitlines())


def judge_link(angle, load_commands, undefined):
    """The results for one relinked executable, from its `otool -L` and `nm -u` output."""
    glkit = loads_glkit(load_commands)
    if not angle:
        return [(PASS if glkit else FAIL, "loads GLKit" if glkit else "does not load GLKit")]
    glk = [s for s in undefined.split() if GLK_SYMBOL.search(s)]
    return [(FAIL if glkit else PASS, "loads GLKit" if glkit else "does not load GLKit"),
            (FAIL if glk else PASS, f"undefined GLK symbols: {', '.join(glk)}" if glk else "no undefined GLK symbol")]


def relink(folder, work, lua):
    """Copy the folder's template.app into work, relink it; return (is -angle, SDK, the relinked executable)."""
    app, library = os.path.join(folder, "template.app"), os.path.join(folder, "libtemplate", "libtemplate.a")
    for path in (os.path.join(app, "template"), library):
        if not os.path.isfile(path):
            raise CheckError(f"not a built template folder (no {os.path.relpath(path, folder)}): {folder}")
    sdk = run_tool(["plutil", "-extract", "DTPlatformName", "raw", os.path.join(app, "Info.plist")],
                   f"cannot read the SDK of {app}").strip()
    angle = "/MetalANGLE.framework/" in run_tool(["xcrun", "otool", "-L", os.path.join(app, "template")],
                                                  f"cannot read {app}")
    copy = os.path.join(work, "template.app")
    shutil.copytree(app, copy, symlinks=True)
    os.makedirs(os.path.join(copy, ".build", "libtemplate"))
    shutil.copy(library, os.path.join(copy, ".build", "libtemplate"))
    os.makedirs(os.path.join(work, "tmp"))
    lua_dirs = (LIBTEMPLATE_DIR, os.path.join(REPO, "platform", "resources"))
    lua_path = ";".join(os.path.join(d, "?.lua") for d in lua_dirs)
    env = dict(os.environ, LINK_APP=copy, LINK_TMP=os.path.join(work, "tmp"), LINK_SDK=sdk, LUA_PATH=lua_path,
               LUA_CPATH=os.path.join(os.path.dirname(LUA), "?.so"))
    try:
        done = subprocess.run([lua, "-e", LINK_LUA], capture_output=True, text=True, env=env)
    except OSError as e:
        raise CheckError(f"cannot run Builder.lua: {e}")
    if done.returncode != 0:
        raise CheckError(f"Builder.lua failed on {folder}: {(done.stderr or done.stdout).strip()}")
    return angle, sdk, os.path.join(copy, "template")


def run_link(folders, lua=LUA):
    """Relink each template folder and judge what the output loads; return the exit code."""
    outcomes = []
    for folder in folders:
        work = tempfile.mkdtemp(prefix="rendering-checks-")
        try:
            angle, sdk, exe = relink(folder, work, lua)
            results = judge_link(angle, run_tool(["xcrun", "otool", "-L", exe], "cannot read the relinked app"),
                                 run_tool(["xcrun", "nm", "-u", exe], "cannot read the relinked app"))
        except CheckError as e:
            print(f"rendering-checks link: {UNKNOWN} {folder}: cannot check: {e}", flush=True)
            outcomes.append(UNKNOWN)
            continue
        finally:
            shutil.rmtree(work, ignore_errors=True)
        variant = f"{'-angle' if angle else 'normal'} {sdk}"
        for status, text in results:
            print(f"rendering-checks link: {status} {variant} {folder}: {text}", flush=True)
        outcomes.append(scenario_outcome(results))
    print(f"rendering-checks link: {outcomes.count(PASS)} of {len(outcomes)} templates passed", flush=True)
    if FAIL in outcomes:
        return 1
    return 2 if UNKNOWN in outcomes else 0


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


def probe_log(*events):
    """Probe log text from (t, event) pairs, as the present counter writes it."""
    return "".join(f"PROBE {n} t={t:.3f} pid=7 state=Active scene=0 {event}\n"
                   for n, (t, event) in enumerate(events, 1))


def totals(why, presents, lua="none"):
    return f"TOTALS({why}) present A={presents} I=0 B=0 display A={presents} I=0 B=0 lua {lua}"


def lua(frame, suspends=0, resumes=0):
    return f"frame={frame} suspend={suspends} resume={resumes}"


def background_display_log(presents_after):
    return probe_log((1, "loaded"), (1, "hooked -[EAGLContext presentRenderbuffer:]"),
                     (2, f"NOTE {BACKGROUND}"), (2, totals("note", 50, lua(40, 1))),
                     (6, "CMD probe.display"), (6, totals("after display", 50 + presents_after, lua(40, 1))),
                     (10, totals("cmd", 50 + presents_after, lua(40, 1))))


CLOSING_LINE = re.compile(r".*TOTALS\(cmd\).*\n")
PROBE_START = ((1, "loaded"), (1, "hooked -[EAGLContext presentRenderbuffer:]"))


def launch_log(presents_at_launch, presents_later=150):
    """A cold launch whose first frame is, or is not, among the presents made before the scene connects."""
    return probe_log(*PROBE_START, (1, f"NOTE {LAUNCHED}"), (1, totals("note", presents_at_launch, lua(0))),
                     (8, totals("cmd", presents_later, lua(150))))


def suspended_presents_log(presents_after):
    """An alert while running, then a controller; the presents, if any, start after the controller is gone."""
    return probe_log(*PROBE_START, (8, f"NOTE {RESIGNED}"), (8, totals("note", 200, lua(200, 1))),
                     (12, "CMD probe.vc"), (12, totals("after vc", 200, lua(200, 1))),
                     (13, totals("tick", 200 + presents_after, lua(200, 1))),
                     (18, totals("cmd", 200 + presents_after, lua(200, 1))))


def alert_launch_log(alert_up):
    """Scenario 8's log: the process stays inactive under the alert, or becomes active because there is none."""
    active = [] if alert_up else [(2, f"NOTE {ACTIVE}"), (2, totals("note", 1, lua(0)))]
    return probe_log(*PROBE_START, (1, f"NOTE {LAUNCHED}"), (1, totals("note", 1, lua(0))), *active,
                     (12, totals("cmd", 150, lua(150))))


def covered_log(frames_while_covered, frames_after=150):
    """Scenario 10: covered at frame 200, home, back and active for 6 s, uncovered."""
    end = 200 + frames_while_covered
    return probe_log(*PROBE_START, (8, "CMD probe.cover"), (8, totals("after cover", 200, lua(191))),
                     (12, f"NOTE {BACKGROUND}"), (12, totals("note", 200, lua(200, 1))),
                     (22, f"NOTE {FOREGROUND}"), (22, totals("note", 200, lua(200, 1))),
                     (22, f"NOTE {ACTIVE}"), (22, totals("note", 200, lua(200, 1, 1))),
                     (27, totals("tick", end, lua(end, 1, 1))),
                     (28, "CMD probe.uncover"), (28, totals("after uncover", end + 1, lua(end + 1, 1, 1))),
                     (32, totals("cmd", end + frames_after, lua(end + frames_after, 1, 1))))


def home_cycles_log(frames_after_return):
    events = [(1, "loaded"), (1, "hooked -[EAGLContext presentRenderbuffer:]"),
              (1, f"NOTE {FOREGROUND}"), (1, totals("note", 1, lua(0)))]
    t, frame, presents = 2, 30, 30
    for _ in range(HOME_CYCLES):
        events += [(t, f"NOTE {BACKGROUND}"), (t, totals("note", presents, lua(frame, 1))),
                   (t + 10, f"NOTE {FOREGROUND}"), (t + 10, totals("note", presents, lua(frame, 1)))]
        frame += frames_after_return
        presents += 30
        events.append((t + 11, totals("tick", presents, lua(frame, 1, 1))))
        t += 16
    events.append((t, totals("cmd", presents, lua(frame, 1, 1))))
    return probe_log(*events)


def judged(scenario, text):
    return scenario_outcome(judge_log(scenario, text))


def check_judge(work):
    fixed = background_display_log(0)
    cut = fixed[:fixed.index("TOTALS(after display)") + 20]
    relaunched = home_cycles_log(30) + probe_log((60, "loaded"), (60, totals("tick", 1, lua(1))))
    no_frame_at_return = probe_log((1, "loaded"), (1, "hooked -[EAGLContext presentRenderbuffer:]"),
                                   (2, f"NOTE {BACKGROUND}"), (2, totals("note", 1)),
                                   (6, "CMD probe.vc"), (6, totals("after vc", 1)),
                                   (12, f"NOTE {FOREGROUND}"), (12, totals("note", 1)),
                                   (13, totals("tick", 30, lua(30))), (18, totals("cmd", 180, lua(180))))
    no_lua = re.sub(r"lua frame=\S+ suspend=\S+ resume=\S+", "lua none", home_cycles_log(30))
    never_active = probe_log((1, "loaded"), (2, f"NOTE {BACKGROUND}"), (2, totals("note", 40, lua(40, 1))),
                             (12, f"NOTE {FOREGROUND}"), (12, totals("note", 40, lua(40, 1))),
                             (13, totals("tick", 70, lua(70, 1, 1))), (18, totals("cmd", 220, lua(220, 1, 1))))
    presented = suspended_presents_log(165)
    checks = [
        ("the judge passes scenario 4 with no present after the background", judged(4, fixed) == PASS),
        ("the judge fails scenario 4 on one present after the background",
         judged(4, background_display_log(1)) == FAIL),
        ("a log cut off inside a line is judged on whole lines and cannot pass", judged(4, cut) == UNKNOWN),
        ("an empty log cannot be judged", judged(4, "") == UNKNOWN),
        ("a log whose counter found no present cannot be judged",
         judged(4, fixed.replace("hooked -[EAGLContext presentRenderbuffer:]", "MISSING present")) == UNKNOWN),
        ("three returns with Lua frames running again pass scenario 3", judged(3, home_cycles_log(30)) == PASS),
        ("Lua frames that stay still after a return fail scenario 3", judged(3, home_cycles_log(0)) == FAIL),
        ("a second process fails scenario 3", judged(3, relaunched) == FAIL),
        ("a log with no Lua report leaves the frame checks unjudged", judged(3, no_lua) == UNKNOWN),
        ("a return with no Lua frame reported yet leaves scenario 5 unjudged",
         judged(5, no_frame_at_return) == UNKNOWN),
        ("one suspend and one resume pass scenario 6", judged(6, never_active) == PASS),
        ("two suspends fail scenario 6", judged(6, never_active.replace("suspend=1", "suspend=2")) == FAIL),
        ("no present under the alert passes scenario 7", judged(7, suspended_presents_log(0)) == PASS),
        ("presents under the alert fail scenario 7", judged(7, presented) == FAIL),
        ("the same log cut right after the controller cannot pass scenario 7",
         judged(7, presented[:presented.index("\n", presented.index("TOTALS(after vc)")) + 1]) == UNKNOWN),
        ("a log with no closing totals cannot pass scenario 4", judged(4, CLOSING_LINE.sub("", fixed)) == UNKNOWN),
        ("a log cut inside its closing line cannot pass scenario 4", judged(4, fixed[:-3]) == UNKNOWN),
        ("a cut log with a present after the background still fails scenario 4",
         judged(4, CLOSING_LINE.sub("", background_display_log(1))) == FAIL),
        ("one present before the scene connects passes scenarios 1 and 2",
         [judged(n, launch_log(1)) for n in (1, 2)] == [PASS, PASS]),
        ("a lost first frame fails scenario 1, with no present at all or later ones",
         [judged(1, launch_log(0, later)) for later in (0, 150)] == [FAIL, FAIL]),
        ("a first frame that comes only after the splash fails scenario 2", judged(2, launch_log(0)) == FAIL),
        ("two presents before the scene connects fail scenarios 1 and 2",
         [judged(n, launch_log(2)) for n in (1, 2)] == [FAIL, FAIL]),
        ("Lua frames still while covered and running once uncovered pass scenario 10",
         judged(10, covered_log(0)) == PASS),
        ("Lua frames running while covered fail scenario 10", judged(10, covered_log(170)) == FAIL),
        ("Lua frames that stay still once uncovered fail scenario 10", judged(10, covered_log(0, 0)) == FAIL),
        ("scenario 10 with no return to active cannot be judged",
         judged(10, covered_log(0).replace(ACTIVE, "other")) == UNKNOWN),
        ("scenario 10 cannot be judged on MetalANGLE",
         judged(10, covered_log(170).replace("EAGLContext presentRenderbuffer:", "MGLLayer present")) == UNKNOWN),
    ]
    return checks + check_screenshot_judge(work)


def bitmap(path, colour, width=16, height=16):
    """A 24-bit BMP of one colour, given as (r, g, b)."""
    row = bytes(reversed(colour)) * width + b"\0" * ((4 - width * 3 % 4) % 4)
    pixels = row * height
    header = (b"BM" + (54 + len(pixels)).to_bytes(4, "little") + bytes(4) + (54).to_bytes(4, "little")
              + (40).to_bytes(4, "little") + width.to_bytes(4, "little") + height.to_bytes(4, "little")
              + (1).to_bytes(2, "little") + (24).to_bytes(2, "little") + bytes(24))
    with open(path, "wb") as f:
        f.write(header + pixels)


def check_screenshot_judge(work):
    def outcome(name, colour, log):
        bmp, png = os.path.join(work, f"{name}.bmp"), os.path.join(work, f"{name}.png")
        bitmap(bmp, colour)
        run_tool(["sips", "-s", "format", "png", bmp, "--out", png], "cannot make a test screenshot")
        if log is not None:
            with open(os.path.join(work, f"{name}.log"), "w") as f:
                f.write(log)
        return {0: PASS, 1: FAIL, 2: UNKNOWN}[judge_file(8, png)]

    scene, black = (138, 61, 15), (0, 0, 0)
    return [("a dimmed scene behind an alert passes scenario 8",
             outcome("scene", scene, alert_launch_log(True)) == PASS),
            ("a black screen fails scenario 8", outcome("black", black, alert_launch_log(True)) == FAIL),
            ("an alert that never came up leaves scenario 8 unjudged",
             outcome("no-alert", scene, alert_launch_log(False)) == UNKNOWN),
            ("a screenshot with no log beside it leaves scenario 8 unjudged",
             outcome("no-log", scene, None) == UNKNOWN)]


def check_link_judge():
    angle = "\t@rpath/MetalANGLE.framework/MetalANGLE (compatibility version 0.0.0)\n"
    glkit = "\t/System/Library/Frameworks/GLKit.framework/GLKit (compatibility version 1.0.0)\n"
    glk = "_glClear\n_OBJC_CLASS_$_GLKView\n"

    def outcome(*args):
        return scenario_outcome(judge_link(*args))

    return [("an -angle output with no GLKit and no GLK symbol passes", outcome(True, angle, "_glClear\n") == PASS),
            ("an -angle output that loads GLKit fails", outcome(True, angle + glkit, "_glClear\n") == FAIL),
            ("an -angle output with an undefined GLK symbol fails", outcome(True, angle, glk) == FAIL),
            ("a normal output that loads GLKit passes", outcome(False, glkit, glk) == PASS),
            ("a normal output that lost GLKit fails", outcome(False, "", glk) == FAIL)]


def check_link_cannot_check(work):
    folder = os.path.join(work, "template-folder")
    app = os.path.join(folder, "template.app")
    os.makedirs(os.path.join(folder, "libtemplate"))
    os.makedirs(app)
    shutil.copy("/usr/bin/true", os.path.join(app, "template"))
    run_tool(["plutil", "-create", "xml1", os.path.join(app, "Info.plist")], "cannot make the template folder")
    run_tool(["plutil", "-insert", "DTPlatformName", "-string", "iphonesimulator", os.path.join(app, "Info.plist")],
             "cannot make the template folder")

    def code(lua):
        return "cannot check" if run_link([folder], lua) == 2 else "checked"

    checks = [("a template folder with no libtemplate.a cannot check", code("/usr/bin/false") == "cannot check")]
    with open(os.path.join(folder, "libtemplate", "libtemplate.a"), "w"):
        pass
    checks.append(("a failed relink cannot check", code("/usr/bin/false") == "cannot check"))
    checks.append(("a relink that cannot start cannot check",
                   code(os.path.join(work, "missing", "lua")) == "cannot check"))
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
                   + check_cannot_check(work, binary, app) + check_judge(work) + check_link_judge()
                   + check_link_cannot_check(work))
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


def scenario_numbers(text):
    try:
        return [int(n) for n in text.split(",")]
    except ValueError:
        raise CheckError(f"--scenarios takes numbers separated by commas: {text}")


def lifecycle_command(args):
    if args.judge:
        scenarios = scenario_numbers(args.judge[0])
        if len(scenarios) != 1:
            raise CheckError(f"--judge takes one scenario number: {args.judge[0]}")
        return judge_file(scenarios[0], args.judge[1])
    if not args.template:
        raise CheckError("lifecycle needs a template .app, or --judge")
    return run_lifecycle(os.path.abspath(args.template), scenario_numbers(args.scenarios), args.runtime,
                         args.device_type, args.logs)


def main(argv):
    parser = argparse.ArgumentParser(prog="rendering-checks", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    capture = commands.add_parser("capture")
    capture.add_argument("simulator", help="the Corona Simulator binary (<app>/Contents/MacOS/...)")
    capture.add_argument("--passes", type=int, default=PASSES)
    capture.add_argument("--background", action="store_true", help="mark the Simulator copy LSUIElement")
    lifecycle = commands.add_parser("lifecycle")
    lifecycle.add_argument("template", nargs="?", help="a template .app built for the iOS Simulator")
    lifecycle.add_argument("--scenarios", default=",".join(map(str, LIFECYCLE_SCENARIOS)))
    lifecycle.add_argument("--runtime", default=RUNTIME)
    lifecycle.add_argument("--device-type", default=DEVICE_TYPE)
    lifecycle.add_argument("--logs", help="folder for the probe logs (default: a new temporary folder)")
    lifecycle.add_argument("--judge", nargs=2, metavar=("SCENARIO", "LOG"),
                           help="judge a saved probe log (scenario 8: its screenshot, with its log beside it)")
    link = commands.add_parser("link")
    link.add_argument("templates", nargs="+", help="built template folders (template.app and libtemplate/)")
    commands.add_parser("selftest")
    args = parser.parse_args(argv)
    for signum in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(signum, stop)
    if args.command == "selftest":
        return selftest()
    if args.command == "lifecycle":
        return lifecycle_command(args)
    if args.command == "link":
        return run_link([os.path.abspath(t) for t in args.templates])
    return run_capture(os.path.abspath(args.simulator), args.passes, args.background)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except CheckError as e:
        print(f"rendering-checks: cannot check: {e}", file=sys.stderr)
        sys.exit(2)
