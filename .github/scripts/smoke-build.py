#!/usr/bin/env python3
"""smoke-build: package a tiny project with a built engine's CoronaBuilder and check what comes out.

Modes:

    run <dmg or dir>       copy `Corona Simulator.app` and `Native/` out of the Simulator DMG (or out of a
                           dir that holds both, such as an installed engine), then package
                           .github/smoke-build/project as an Android APK and AAB, as an iOS simulator
                           app and as a web app (with the engine's webtemplate.zip) with the copied
                           CoronaBuilder, and check each package's contents.
        --browser PROGRAM  also open the web app's debug page in that Chrome, headless and muted, from a
                           server on 127.0.0.1, and wait for the line the smoke project prints.
        --expect-java V    also check the engine's bundled Java: its `release` names version V, bin/java
                           and bin/jlink hold arm64 and x86_64, it has no CDS archive (.jsa), and
                           `jlink --version` prints one line under each architecture this Mac runs.
        --keep DIR         copy the packages out into DIR (new or empty), also when a check fails.
        --project DIR      package DIR instead of .github/smoke-build/project, with the plugin archives
                           of ~/Solar2DPlugins when there is one.
    selftest <dmg or dir>  plant broken templates in copies of that layout (the iOS simulator template
                           without its executable, Corona.aar without libcorona.so or without one ABI,
                           a webtemplate.zip whose JavaScript has a broken loadPackage definition)
                           and check that `run` fails on each and passes on the unbroken layout.
        --expect-java V    also pass that check on the unbroken layout, and fail it on copies whose
                           Java has another version, a single-arch bin/java, a .jsa, no bin/jlink, or a
                           bin/jlink whose --version prints a warning line before the version.

Needs JAVA_HOME (a JDK Gradle runs on) and ANDROID_HOME (an Android SDK). GRADLE_USER_HOME is passed
through and defaults to ~/.gradle. Xcode is the active one (DEVELOPER_DIR); its iphoneos SDK must be
listed in the engine's iOS-SDKs.json.

Exit: 0 every check passed, 1 a check failed (or a selftest expectation was wrong),
2 cannot check (missing JDK or Android SDK, a DMG that does not mount, no engine layout).
"""

import argparse
import functools
import http.server
import json
import os
import plistlib
import re
import select
import shutil
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import zipfile

PROJECT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "smoke-build", "project")
APP_NAME = "Smoke"
SIMULATOR_APP = "Corona Simulator.app"
NATIVE = "Native"
PLUGIN_STORAGE = "Solar2DPlugins"
RESOURCES = os.path.join(SIMULATOR_APP, "Contents", "Resources")
CORONA_BUILDER = os.path.join(NATIVE, "Corona", "mac", "bin", "CoronaBuilder.app", "Contents", "MacOS", "CoronaBuilder")
ENGINE_JAVA_HOME = os.path.join(SIMULATOR_APP, "Contents", "jre", "jdk", "Contents", "Home")
ENGINE_JAVA = os.path.join(ENGINE_JAVA_HOME, "bin", "java")
CORONA_AAR = os.path.join(NATIVE, "Corona", "android", "lib", "gradle", "Corona.aar")
WEB_TEMPLATE = os.path.join(RESOURCES, "webtemplate.zip")
WEB_TEMPLATE_JS = "html/coronaHtml5App.js"
MACHO_MAGICS = {
    bytes.fromhex(m) for m in ("feedface", "feedfacf", "cefaedfe", "cffaedfe", "cafebabe", "cafebabf")
}
ANDROID_ABIS = ("arm64-v8a", "armeabi-v7a", "x86", "x86_64")
IOS_SIMULATOR_ARCHS = {"arm64", "x86_64"}
JAVA_ARCHS = {"arm64", "x86_64"}
OUTPUT_TAIL_LINES = 40
HTML5_FILES = ("index.html", "index-debug.html", "index-nosplash.html", f"{APP_NAME}.data", f"{APP_NAME}.bin")
WASM_MARK = b"\0asm"
# The packager fills the loadPackage call; a packager that matches the definition instead leaves it broken.
# Older templates define it as `var loadPackage=function(metadata){`, newer ones as `function loadPackage(metadata){`.
LOAD_PACKAGE_HEAD = r"(function loadPackage|loadPackage\s*=\s*function)\s*\("
LOAD_PACKAGE_DEFINITION = re.compile(LOAD_PACKAGE_HEAD + r"\s*[A-Za-z_$][\w$]*\s*\)\s*\{")
PLACEHOLDER = re.compile(r"CORONA_\w*PLACEHOLDER")
PAGE = "index-debug.html"
PAGE_LINE = "smoke-build: the project runs"
PAGE_WAIT_SECONDS = 60
BROWSER_FLAGS = ("--headless=new", "--mute-audio", "--disable-background-networking", "--disable-component-update",
                 "--no-first-run", "--disable-sync", "--use-mock-keychain", "--remote-debugging-pipe")


class SmokeError(Exception):
    pass


class Checks:
    """Prints one line per check and remembers the names of the failed ones."""

    def __init__(self):
        self.failed = []

    def record(self, name, ok, detail=""):
        suffix = f": {detail}" if detail else ""
        print(f"smoke-build: {'ok' if ok else 'FAIL'}: {name}{suffix}", flush=True)
        if not ok:
            self.failed.append(name)
        return ok


# ---------------------------------------------------------------- the engine layout

def copy_tree(src, dst):
    done = subprocess.run(["ditto", "--clone", src, dst], capture_output=True, text=True)
    if done.returncode != 0:
        raise SmokeError(f"cannot copy {src}: {done.stderr.strip()}")


def find_layout(root):
    """The dir holding both `Corona Simulator.app` and `Native/`: root itself or one level down (the DMG)."""
    candidates = [root] + sorted(os.path.join(root, name) for name in os.listdir(root))
    for folder in candidates:
        if os.path.isdir(os.path.join(folder, SIMULATOR_APP)) and os.path.isdir(os.path.join(folder, NATIVE)):
            return folder
    raise SmokeError(f"no {SIMULATOR_APP} and {NATIVE}/ side by side in {root} or one level below it")


def copy_layout(root, dst):
    layout = find_layout(root)
    os.makedirs(dst)
    for name in (SIMULATOR_APP, NATIVE):
        copy_tree(os.path.join(layout, name), os.path.join(dst, name))


def mount(dmg, mount_point):
    done = subprocess.run(["hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen",
                           "-mountpoint", mount_point, dmg], capture_output=True, text=True)
    if done.returncode != 0:
        raise SmokeError(f"cannot mount {dmg}: {done.stderr.strip()}")


def detach(mount_point):
    if subprocess.run(["hdiutil", "detach", mount_point], capture_output=True).returncode == 0:
        return
    done = subprocess.run(["hdiutil", "detach", "-force", mount_point], capture_output=True, text=True)
    if done.returncode != 0:
        raise SmokeError(f"cannot detach {mount_point}: {done.stderr.strip()}")


def copy_engine(source, dst, work):
    """Copy the engine layout out of a DMG (mounted read-only, detached again) or out of a dir."""
    if os.path.isdir(source):
        copy_layout(source, dst)
        return
    if not os.path.isfile(source):
        raise SmokeError(f"no such DMG or dir: {source}")
    mount_point = os.path.join(work, "mount")
    os.makedirs(mount_point)
    mount(source, mount_point)
    try:
        copy_layout(mount_point, dst)
    finally:
        detach(mount_point)


# ---------------------------------------------------------------- environment

def build_env(work, layout):
    java_home = os.environ.get("JAVA_HOME", "")
    if not os.path.isfile(os.path.join(java_home, "bin", "java")):
        raise SmokeError("no JDK: set JAVA_HOME to a JDK the engine's Gradle build runs on")
    android_home = os.environ.get("ANDROID_HOME", "")
    if not os.path.isdir(android_home):
        raise SmokeError("no Android SDK: set ANDROID_HOME")
    env = dict(os.environ)
    env["GRADLE_USER_HOME"] = env.get("GRADLE_USER_HOME") or os.path.expanduser("~/.gradle")
    home = os.path.join(work, "home")
    corona_support = os.path.join(home, "Library", "Application Support", "Corona")
    os.makedirs(corona_support)
    os.symlink(os.path.join(layout, NATIVE), os.path.join(corona_support, NATIVE))
    env["HOME"] = home
    return env


def link_plugin_storage(env):
    """CoronaBuilder takes local plugin archives from $HOME/Solar2DPlugins; another project may need the real ones."""
    real = os.path.join(os.path.expanduser("~"), PLUGIN_STORAGE)
    if os.path.isdir(real):
        os.symlink(real, os.path.join(env["HOME"], PLUGIN_STORAGE))


def active_ios_sdk():
    done = subprocess.run(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"], capture_output=True, text=True)
    if done.returncode != 0:
        raise SmokeError(f"cannot read the active iphoneos SDK version: {done.stderr.strip()}")
    return done.stdout.strip()


def ios_target_version(layout, sdk):
    """The template version CoronaBuilder picks for this SDK (CoronaBuilder.lua: last exact xcodeVersion match)."""
    path = os.path.join(layout, RESOURCES, "iOS-SDKs.json")
    try:
        with open(path, encoding="utf-8") as f:
            entries = json.load(f)["ios"]
    except (OSError, ValueError, KeyError) as e:
        raise SmokeError(f"cannot read {path}: {e}")
    matches = [e.get("coronaVersion") for e in entries if e.get("xcodeVersion") == sdk]
    listed = sorted({e["xcodeVersion"] for e in entries if "xcodeVersion" in e})
    return (matches[-1] if matches else None), listed


def simulator_template(layout, target_version):
    """Same name as Rtt_IOSAppPackager.mm builds: <platform>_<version / 10000, one decimal>.tar.bz."""
    name = f"iphonesimulator_{target_version / 10000:.1f}.tar.bz"
    return os.path.join(layout, RESOURCES, "iostemplate", name)


# ---------------------------------------------------------------- packaging

def lua_string(value):
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def write_params(path, params):
    fields = ", ".join(f"{key}={lua_string(value)}" for key, value in sorted(params.items()))
    with open(path, "w", encoding="utf-8") as f:
        f.write(f"return {{ {fields} }}\n")


def package(platform, spec, layout, work, env, checks):
    """Run CoronaBuilder for one platform; return the output path, or None when the pack failed."""
    out_dir = os.path.join(work, "out", platform)
    os.makedirs(out_dir)
    params_path = os.path.join(work, f"params-{platform}.lua")
    params = dict(spec["params"], appName=APP_NAME, appVersion="1.0",
                  projectPath=os.path.join(work, "project"), dstPath=out_dir)
    params.update({key: os.path.join(layout, path) for key, path in spec.get("layout_params", {}).items()})
    write_params(params_path, params)
    done = subprocess.run([os.path.join(layout, CORONA_BUILDER), "build", "--lua", params_path],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env)
    if done.returncode != 0:
        tail = done.stdout.splitlines()[-OUTPUT_TAIL_LINES:]
        print("\n".join(f"    {line}" for line in tail))
        checks.record(f"{platform} pack", False, f"CoronaBuilder exited {done.returncode}")
        return None
    output = os.path.join(out_dir, spec["output"])
    if not checks.record(f"{platform} pack", os.path.exists(output), f"{spec['output']} written"):
        return None
    return output


# ---------------------------------------------------------------- package checks

def template_libs(layout):
    """For each ABI the engine ships, every native library any ABI of Corona.aar has: one lost ABI or library fails."""
    with zipfile.ZipFile(os.path.join(layout, CORONA_AAR)) as aar:
        found = {m.group(1) for m in (re.match(r"jni/[^/]+/([^/]+\.so)$", n) for n in aar.namelist()) if m}
    return {abi: sorted(found | {"libcorona.so"}) for abi in ANDROID_ABIS}


def is_whole_elf(data):
    """An ELF file whose section header table, its last part, ends inside the file."""
    if len(data) < 64 or data[:4] != b"\x7fELF":
        return False
    wide = data[4] == 2
    offset = int.from_bytes(data[40:48] if wide else data[32:36], "little")
    size, count = (int.from_bytes(data[i:i + 2], "little") for i in ((58, 60) if wide else (46, 48)))
    return 0 < offset and offset + size * count <= len(data)


def verify_apk(apk, layout, checks):
    try:
        with zipfile.ZipFile(apk) as archive:
            names = set(archive.namelist())
    except zipfile.BadZipFile as e:
        checks.record("android apk readable", False, str(e))
        return
    checks.record("android classes.dex", any(re.fullmatch(r"classes\d*\.dex", n) for n in names))
    for required in ("AndroidManifest.xml", "assets/resource.car"):
        checks.record(f"android {required}", required in names)
    with zipfile.ZipFile(apk) as archive:
        for abi, libs in template_libs(layout).items():
            for lib in libs:
                name = f"lib/{abi}/{lib}"
                checks.record(f"android {name}", name in names and is_whole_elf(archive.read(name)))


def lipo_archs(path):
    return set(subprocess.run(["lipo", "-archs", path], capture_output=True, text=True).stdout.split())


def is_macho(path):
    with open(path, "rb") as f:
        return f.read(4) in MACHO_MAGICS


def verify_app(app, layout, checks):
    plist_path = os.path.join(app, "Info.plist")
    if not checks.record("ios Info.plist", os.path.isfile(plist_path)):
        return
    try:
        with open(plist_path, "rb") as f:
            executable_name = plistlib.load(f).get("CFBundleExecutable", "")
    except plistlib.InvalidFileException as e:
        checks.record("ios Info.plist readable", False, str(e))
        return
    executable = os.path.join(app, executable_name)
    if not checks.record("ios executable", bool(executable_name) and os.path.isfile(executable) and is_macho(executable),
                         executable_name or "no CFBundleExecutable"):
        return
    archs = lipo_archs(executable)
    checks.record("ios arches", archs == IOS_SIMULATOR_ARCHS,
                  f"{' '.join(sorted(archs))}, expected {' '.join(sorted(IOS_SIMULATOR_ARCHS))}")
    checks.record("ios resource.corona-archive", os.path.isfile(os.path.join(app, "resource.corona-archive")))
    codesign = subprocess.run(["codesign", "-v", app], capture_output=True, text=True)
    checks.record("ios codesign", codesign.returncode == 0, codesign.stderr.strip())


def verify_html5(app, layout, checks):
    for name in HTML5_FILES:
        checks.record(f"html5 {name}", os.path.isfile(os.path.join(app, name)))
    try:
        with zipfile.ZipFile(os.path.join(app, f"{APP_NAME}.bin")) as archive:
            wasm = archive.read(f"{APP_NAME}.wasm")
            js = archive.read(f"{APP_NAME}.js").decode("utf-8", "replace")
    except (OSError, KeyError, zipfile.BadZipFile) as e:
        checks.record(f"html5 {APP_NAME}.bin readable", False, str(e))
        return
    checks.record(f"html5 {APP_NAME}.wasm", wasm.startswith(WASM_MARK), "starts with the WebAssembly mark")
    checks.record(f"html5 {APP_NAME}.js names /resource.car", '"filename":"/resource.car"' in js)
    placeholders = sorted(set(PLACEHOLDER.findall(js)))
    checks.record(f"html5 {APP_NAME}.js no placeholder", not placeholders, ", ".join(placeholders))
    checks.record(f"html5 {APP_NAME}.js defines loadPackage", bool(LOAD_PACKAGE_DEFINITION.search(js)))


# ---------------------------------------------------------------- the web app in a browser

class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


class DevTools:
    """Chrome's DevTools protocol over --remote-debugging-pipe: Chrome reads fd 3, writes fd 4, NUL ends a message."""

    def __init__(self, browser, profile):
        commands_read, self.commands = os.pipe()
        self.events, events_write = os.pipe()

        def wire():
            ends = os.dup(commands_read), os.dup(events_write)
            os.dup2(ends[0], 3)
            os.dup2(ends[1], 4)

        self.process = subprocess.Popen([browser, *BROWSER_FLAGS, f"--user-data-dir={profile}", "about:blank"],
                                        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                        stderr=subprocess.DEVNULL, pass_fds=(3, 4), preexec_fn=wire)
        os.close(commands_read)
        os.close(events_write)
        self.buffer = b""
        self.last_id = 0

    def send(self, method, params=None, session=None):
        self.last_id += 1
        message = {"id": self.last_id, "method": method, "params": params or {}}
        if session:
            message["sessionId"] = session
        os.write(self.commands, json.dumps(message).encode() + b"\0")
        return self.last_id

    def messages(self, deadline):
        """Every message Chrome sends until the deadline, or until it closes the pipe."""
        while True:
            while b"\0" in self.buffer:
                message, _nul, self.buffer = self.buffer.partition(b"\0")
                yield json.loads(message)
            left = deadline - time.monotonic()
            if left <= 0 or not select.select([self.events], [], [], left)[0]:
                return
            chunk = os.read(self.events, 65536)
            if not chunk:
                return
            self.buffer += chunk

    def call(self, method, params=None, session=None, deadline=0):
        sent = self.send(method, params, session)
        for message in self.messages(deadline):
            if message.get("id") == sent:
                if "error" in message:
                    raise SmokeError(f"{method}: {message['error'].get('message')}")
                return message.get("result", {})
        raise SmokeError(f"no answer to {method}")

    def close(self):
        """End the Chrome this object started, by its process id."""
        self.process.terminate()
        try:
            self.process.wait(10)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()
        os.close(self.commands)
        os.close(self.events)


def wait_for_page(devtools, url, deadline):
    """Open url in a new tab; return Chrome's version, whether PAGE_LINE was printed, and the first exception."""
    version = devtools.call("Browser.getVersion", deadline=deadline).get("product", "Chrome")
    target = devtools.call("Target.createTarget", {"url": "about:blank"}, deadline=deadline)["targetId"]
    session = devtools.call("Target.attachToTarget", {"targetId": target, "flatten": True},
                            deadline=deadline)["sessionId"]
    devtools.call("Runtime.enable", session=session, deadline=deadline)
    devtools.send("Page.navigate", {"url": url}, session)
    exception = ""
    for message in devtools.messages(deadline):
        params = message.get("params", {})
        if message.get("method") == "Runtime.consoleAPICalled":
            if PAGE_LINE in " ".join(str(arg.get("value", "")) for arg in params.get("args", [])):
                return version, True, exception
        elif message.get("method") == "Runtime.exceptionThrown" and not exception:
            details = params.get("exceptionDetails", {})
            exception = details.get("exception", {}).get("description") or details.get("text", "")
    return version, False, exception


def open_page(app, browser, work, checks):
    """Serve the web app on 127.0.0.1 and wait, with a limit, for its debug page to print PAGE_LINE."""
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(QuietHandler, directory=app))
    devtools = DevTools(browser, os.path.join(work, "chrome-profile"))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{server.server_address[1]}/{PAGE}"
    try:
        version, printed, exception = wait_for_page(devtools, url, time.monotonic() + PAGE_WAIT_SECONDS)
        detail = f"{version}, {PAGE}, " + (f"printed {PAGE_LINE!r}" if printed else
                                           f"did not print {PAGE_LINE!r} within {PAGE_WAIT_SECONDS} s")
        checks.record("html5 page", printed, detail + (f"; first exception: {exception}" if exception else ""))
    except SmokeError as e:
        checks.record("html5 page", False, f"{browser}: {e}")
    finally:
        devtools.close()
        server.shutdown()
        server.server_close()


# ---------------------------------------------------------------- the engine's Java

def java_release_versions(home):
    """JAVA_VERSION and JAVA_RUNTIME_VERSION up to its first "-" (21.0.13.1 and 21.0.13.1+2 for 21.0.13.1+2-LTS)."""
    try:
        with open(os.path.join(home, "release"), encoding="utf-8") as f:
            fields = dict(re.findall(r'^(\w+)="(.*)"$', f.read(), re.M))
    except OSError:
        return set()
    return {fields.get("JAVA_VERSION", ""), fields.get("JAVA_RUNTIME_VERSION", "").split("-")[0]} - {""}


def runnable_archs():
    return sorted(a for a in JAVA_ARCHS
                  if subprocess.run(["arch", f"-{a}", "/usr/bin/true"], capture_output=True).returncode == 0)


def cds_archives(home):
    return sorted(os.path.relpath(os.path.join(folder, name), home)
                  for folder, _dirs, names in os.walk(home) for name in names if name.endswith(".jsa"))


def check_java(layout, expected, checks):
    """The bundled home is the expected universal Java; a foreign-arch CDS archive breaks AGP's read of `jlink --version`."""
    home = os.path.join(layout, ENGINE_JAVA_HOME)
    versions = java_release_versions(home)
    checks.record("java version", expected in versions,
                  f"release names {', '.join(sorted(versions)) or 'nothing'}, expected {expected}")
    for tool in ("java", "jlink"):
        archs = lipo_archs(os.path.join(home, "bin", tool))
        checks.record(f"java bin/{tool} arches", archs == JAVA_ARCHS,
                      f"{' '.join(sorted(archs)) or 'none'}, expected {' '.join(sorted(JAVA_ARCHS))}")
    jsa = cds_archives(home)
    checks.record("java no CDS archive", not jsa, ", ".join(jsa))
    for arch in runnable_archs():
        done = subprocess.run(["arch", f"-{arch}", os.path.join(home, "bin", "jlink"), "--version"],
                              capture_output=True, text=True)
        lines = done.stdout.splitlines()
        checks.record(f"java jlink --version under {arch}", done.returncode == 0 and len(lines) == 1,
                      " | ".join(lines) or f"exit {done.returncode}: {done.stderr.strip()}")


# The packages the smoke builds: CoronaBuilder params beyond the common ones, the output, its checks.
# Android has no certificatePath: CoronaBuilder signs with the engine's shipped debug.keystore.
# iOS targets the simulator: with no signing identity CoronaBuilder signs it ad hoc.
# The web app is packed with the engine's own template, not with one CoronaBuilder might find elsewhere.
PACKS = {
    "android": {"params": {"platform": "android", "androidAppPackage": "com.example.smoke"},
                "output": f"{APP_NAME}.apk", "verify": verify_apk},
    "ios": {"params": {"platform": "ios", "targetDevice": "ios-simulator"},
            "output": f"{APP_NAME}.app", "verify": verify_app},
    "html5": {"params": {"platform": "html5"}, "layout_params": {"webtemplate": WEB_TEMPLATE},
              "output": f"{APP_NAME}.html5", "verify": verify_html5},
}


# ---------------------------------------------------------------- run

def smoke(layout, work, expect_java=None, project=None, browser=None):
    """Package and check every entry of PACKS from a copied layout; return the failed check names."""
    checks = Checks()
    # CoronaBuilder falls back to JAVA_HOME when the engine has no Java of its own, which hides the loss.
    checks.record("engine Java", os.path.isfile(os.path.join(layout, ENGINE_JAVA)))
    if expect_java:
        check_java(layout, expect_java, checks)
    env = build_env(work, layout)
    if project:
        link_plugin_storage(env)
    sdk = active_ios_sdk()
    target_version, listed = ios_target_version(layout, sdk)
    if not checks.record("ios sdk listed", target_version is not None,
                         f"active iphoneos SDK {sdk}; iOS-SDKs.json lists {', '.join(listed)}"):
        return checks.failed
    shutil.copytree(project or PROJECT, os.path.join(work, "project"))
    for platform, spec in PACKS.items():
        output = package(platform, spec, layout, work, env, checks)
        if output:
            spec["verify"](output, layout, checks)
    web_app = os.path.join(work, "out", "html5", PACKS["html5"]["output"])
    if not browser:
        print(f"smoke-build: not opened: html5 {PAGE} in a browser (no --browser)", flush=True)
    elif os.path.isdir(web_app):
        open_page(web_app, browser, work, checks)
    return checks.failed


def check_run_options(expect_java, keep, project, browser=None):
    if expect_java is not None and not expect_java:
        raise SmokeError("--expect-java needs a version")
    if keep and os.path.exists(keep) and (not os.path.isdir(keep) or os.listdir(keep)):
        raise SmokeError(f"--keep {keep} exists and is not an empty dir")
    if project and not os.path.isdir(project):
        raise SmokeError(f"no such project dir: {project}")
    if browser and not os.access(browser, os.X_OK):
        raise SmokeError(f"--browser {browser} is not a program")
    if browser and project:
        raise SmokeError("--browser waits for the line the smoke's own project prints: it cannot go with --project")


def keep_packages(work, keep):
    """Copy out/<platform>/ (APK and AAB, iOS app, web app) into keep: what was made, also after a failed check."""
    out = os.path.join(work, "out")
    if os.path.isdir(out):
        copy_tree(out, keep)
        print(f"smoke-build: packages kept in {keep}")


def run(source, expect_java=None, keep=None, project=None, browser=None):
    check_run_options(expect_java, keep, project, browser)
    work = tempfile.mkdtemp(prefix="smoke-build-")
    try:
        layout = os.path.join(work, "layout")
        copy_engine(source, layout, work)
        failed = smoke(layout, work, expect_java, project, browser)
        if keep:
            keep_packages(work, keep)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    if failed:
        print(f"smoke-build: failed: {', '.join(failed)}")
        return 1
    print("smoke-build: passed")
    return 0


# ---------------------------------------------------------------- selftest

def remove_template_executable(layout):
    target_version, _listed = ios_target_version(layout, active_ios_sdk())
    if target_version is None:
        raise SmokeError("the active iphoneos SDK is not listed in iOS-SDKs.json; selftest cannot pick a template")
    path = simulator_template(layout, target_version)
    broken = path + ".broken"
    with tarfile.open(path, "r:bz2") as src, tarfile.open(broken, "w:bz2") as dst:
        for member in src.getmembers():
            if os.path.normpath(member.name) == "template.app/template":
                continue
            dst.addfile(member, src.extractfile(member) if member.isfile() else None)
    os.replace(broken, path)


def remove_from_aar(layout, pattern):
    path = os.path.join(layout, CORONA_AAR)
    broken = path + ".broken"
    with zipfile.ZipFile(path) as src, zipfile.ZipFile(broken, "w") as dst:
        for info in src.infolist():
            if not re.fullmatch(pattern, info.filename):
                dst.writestr(info, src.read(info))
    os.replace(broken, path)


def remove_libcorona(layout):
    remove_from_aar(layout, r"jni/[^/]+/libcorona\.so")


def remove_one_abi(layout):
    remove_from_aar(layout, r"jni/arm64-v8a/.*")


def break_template_js(layout):
    """Give the template's loadPackage definition an object for a parameter, as a packager that matches it leaves it."""
    path = os.path.join(layout, WEB_TEMPLATE)
    broken = path + ".broken"
    with zipfile.ZipFile(path) as src, zipfile.ZipFile(broken, "w", zipfile.ZIP_DEFLATED) as dst:
        for info in src.infolist():
            data = src.read(info)
            if info.filename == WEB_TEMPLATE_JS:
                data, count = re.subn(LOAD_PACKAGE_HEAD.encode() + rb"[^)]*\)", rb'\1({"files":[]})', data, 1)
                if not count:
                    raise SmokeError(f"no loadPackage definition in {WEB_TEMPLATE_JS} of {path}")
            dst.writestr(info, data)
    os.replace(broken, path)


def java_bin(layout, tool):
    return os.path.join(layout, ENGINE_JAVA_HOME, "bin", tool)


def thin_java(layout):
    path = java_bin(layout, "java")
    done = subprocess.run(["lipo", path, "-thin", "arm64", "-output", path + ".thin"], capture_output=True, text=True)
    if done.returncode != 0:
        raise SmokeError(f"cannot thin {path}: {done.stderr.strip()}")
    os.replace(path + ".thin", path)


def add_cds_archive(layout):
    with open(os.path.join(layout, ENGINE_JAVA_HOME, "lib", "server", "classes.jsa"), "wb") as f:
        f.write(b"\0" * 64)


def other_java_version(layout):
    with open(os.path.join(layout, ENGINE_JAVA_HOME, "release"), "w", encoding="utf-8") as f:
        f.write('JAVA_VERSION="0"\nJAVA_RUNTIME_VERSION="0+0"\n')


def remove_jlink(layout):
    os.remove(java_bin(layout, "jlink"))


def warning_jlink(layout):
    path = java_bin(layout, "jlink")
    os.rename(path, path + ".real")
    with open(path, "w", encoding="utf-8") as f:
        f.write('#!/bin/sh\necho "[0.011s][warning][cds] planted warning"\nexec "$0.real" "$@"\n')
    os.chmod(path, 0o755)


SELFTEST_CASES = [
    ("unbroken layout passes", None, None),
    ("iOS simulator template without its executable fails", remove_template_executable, "ios executable"),
    ("Corona.aar without libcorona.so fails", remove_libcorona, "android lib/"),
    ("Corona.aar without one ABI fails", remove_one_abi, "android lib/arm64-v8a/"),
    ("webtemplate.zip whose JavaScript has a broken loadPackage definition fails", break_template_js,
     f"html5 {APP_NAME}.js defines loadPackage"),
]

# Checked with check_java alone: a planted Java changes nothing the packs check.
JAVA_SELFTEST_CASES = [
    ("Java of another version fails", other_java_version, "java version"),
    ("single-arch bin/java fails", thin_java, "java bin/java arches"),
    ("Java with a CDS archive fails", add_cds_archive, "java no CDS archive"),
    ("Java without bin/jlink fails", remove_jlink, "java jlink --version"),
    ("jlink --version printing a warning line first fails", warning_jlink, "java jlink --version"),
]


def selftest_case(base, plant, want_failed_prefix, work, expect_java):
    """With no plant the layout must pass; with one, a check whose name starts with the prefix must fail."""
    layout = os.path.join(work, "layout")
    copy_tree(base, layout)
    if plant:
        plant(layout)
    failed = smoke(layout, work, expect_java)
    if not plant:
        return not failed
    return any(name.startswith(want_failed_prefix) for name in failed)


def java_selftest_case(base, plant, want_failed_prefix, work, expect_java):
    layout = os.path.join(work, "layout")
    copy_tree(base, layout)
    plant(layout)
    checks = Checks()
    check_java(layout, expect_java, checks)
    return any(name.startswith(want_failed_prefix) for name in checks.failed)


def selftest_missing_layout(work):
    try:
        copy_engine(work, os.path.join(work, "layout"), work)
    except SmokeError as e:
        print(f"smoke-build: {e}")
        return True
    return False


def selftest(source, expect_java=None):
    check_run_options(expect_java, None, None)
    work = tempfile.mkdtemp(prefix="smoke-build-selftest-")
    failures = 0
    cases = [(c, selftest_case) for c in SELFTEST_CASES]
    if expect_java:
        cases += [(c, java_selftest_case) for c in JAVA_SELFTEST_CASES]
    try:
        base = os.path.join(work, "base")
        copy_engine(source, base, work)
        results = []
        for index, ((title, plant, want_failed_prefix), run_case) in enumerate(cases):
            print(f"smoke-build selftest: {title}", flush=True)
            case_work = os.path.join(work, f"case-{index}")
            os.makedirs(case_work)
            results.append((title, run_case(base, plant, want_failed_prefix, case_work, expect_java)))
            shutil.rmtree(case_work, ignore_errors=True)
        empty = os.path.join(work, "empty")
        os.makedirs(empty)
        results.append(("a dir with no engine layout cannot be checked", selftest_missing_layout(empty)))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    for title, ok in results:
        print(f"{'ok  ' if ok else 'FAIL'} {title}")
        failures += not ok
    print(f"smoke-build selftest: {failures} failed")
    return 1 if failures else 0


def main(argv):
    parser = argparse.ArgumentParser(prog="smoke-build", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)
    for mode in ("run", "selftest"):
        mode_parser = modes.add_parser(mode)
        mode_parser.add_argument("source", help=f"the Simulator DMG, or a dir holding {SIMULATOR_APP} and {NATIVE}/")
        mode_parser.add_argument("--expect-java", metavar="VERSION",
                                 help="the version the engine's bundled Java must be, e.g. 21.0.13.1 or 21.0.13.1+2")
    modes.choices["run"].add_argument("--keep", metavar="DIR", help="copy the packages out into DIR")
    modes.choices["run"].add_argument("--project", metavar="DIR", help="the project to package instead of the smoke's own")
    modes.choices["run"].add_argument("--browser", metavar="PROGRAM",
                                      help="a Chrome program to open the web app's debug page in, headless and muted")
    args = parser.parse_args(argv)
    source = os.path.abspath(args.source)
    if args.mode == "selftest":
        return selftest(source, args.expect_java)
    return run(source, args.expect_java, args.keep and os.path.abspath(args.keep),
               args.project and os.path.abspath(args.project), args.browser)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except SmokeError as e:
        print(f"smoke-build: cannot check: {e}", file=sys.stderr)
        sys.exit(2)
    except Exception as e:
        print(f"smoke-build: cannot check: unexpected {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(2)
