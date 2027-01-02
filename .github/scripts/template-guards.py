#!/usr/bin/env python3
"""template-guards: check a built iOS or tvOS template against .github/template-guards/policy.json.

Modes:

    check <template output dir> --platform ios|tvos [--policy FILE]
                       read every Mach-O file and static library under the dir (symlinks are
                       not followed) and each .app's Info.plist; fail when a minimum OS is below
                       the policy's minimumOS, or when a linked framework (load commands and
                       auto-link options) or an undefined symbol is on the denylist and not on
                       the allowlist. When the active SDK is newer than the policy's reviewedSdk,
                       print a notice of the obsoleted-marked headers of the linked frameworks
                       that the policy has not reviewed; the notice never changes the exit code.
    selftest           build small binaries with the active Xcode's clang in a temporary dir
                       and check that each guard passes or fails them as it should.

--policy defaults to .github/template-guards/policy.json.

Exit: 0 every guard passed, 1 a guard found a violation (or a selftest case failed),
2 cannot check (a missing tool, an unreadable file, a bad policy, nothing to check).
"""

import argparse
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

DEFAULT_POLICY = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "template-guards", "policy.json")
SDK_NAMES = {"ios": "iphoneos", "tvos": "appletvos"}
MACHO_MAGICS = {
    bytes.fromhex(m) for m in ("feedface", "feedfacf", "cefaedfe", "cffaedfe", "cafebabe", "cafebabf")
}
ARCHIVE_MAGIC = b"!<arch>\n"
OBJC_PREFIXES = ("_OBJC_CLASS_$_", "_OBJC_METACLASS_$_")
DYLIB_COMMANDS = {"LC_LOAD_DYLIB", "LC_LOAD_WEAK_DYLIB", "LC_REEXPORT_DYLIB", "LC_LAZY_LOAD_DYLIB"}
FRAMEWORK_FLAGS = {"-framework", "-weak_framework"}


class CheckError(Exception):
    pass


def version(text):
    try:
        return tuple(int(p) for p in text.strip().split("."))
    except ValueError:
        raise CheckError(f"not a version number: {text!r}")


# ---------------------------------------------------------------- policy

def load_policy(path):
    try:
        with open(path, encoding="utf-8") as f:
            policy = json.load(f)
    except (OSError, ValueError) as e:
        raise CheckError(f"cannot read policy {path}: {e}")
    try:
        version(policy["minimumOS"])
        version(policy["reviewedSdk"])
        headers = set(policy["reviewedHeaders"])
        denylist, allowlist = policy["denylist"], policy["allowlist"]
        for name, entry in denylist.items():
            if not isinstance(entry["frameworks"], list) or not isinstance(entry["symbols"], list):
                raise CheckError(f"policy {path}: denylist {name}: frameworks and symbols must be lists")
    except (KeyError, TypeError) as e:
        raise CheckError(f"policy {path}: missing or malformed field {e}")
    for name, reason in allowlist.items():
        if name not in denylist:
            raise CheckError(f"policy {path}: allowlist entry {name} is not on the denylist")
        if not isinstance(reason, str) or not reason.strip():
            raise CheckError(f"policy {path}: allowlist entry {name} needs a reason")
    policy["reviewedHeaders"] = headers
    return policy


# ---------------------------------------------------------------- inputs

def file_kind(path):
    try:
        with open(path, "rb") as f:
            head = f.read(8)
    except OSError as e:
        raise CheckError(f"cannot read {path}: {e.strerror}")
    if head == ARCHIVE_MAGIC:
        return "archive"
    if head[:4] in MACHO_MAGICS:
        return "macho"
    return None


def find_inputs(root):
    """Mach-O files and static libraries, and the Info.plist of each .app, under root."""
    binaries, plists = [], []
    for folder, _dirs, files in os.walk(root, onerror=walk_error):
        for name in sorted(files):
            path = os.path.join(folder, name)
            if os.path.islink(path) or not os.path.isfile(path):
                continue
            if name == "Info.plist" and folder.endswith(".app"):
                plists.append(path)
            elif file_kind(path):
                binaries.append(path)
    return binaries, plists


def walk_error(error):
    raise CheckError(f"cannot read {error.filename}: {error.strerror}")


def run_tool(args, cwd):
    try:
        done = subprocess.run(["xcrun"] + args, cwd=cwd, capture_output=True, text=True)
    except OSError as e:
        raise CheckError(f"cannot run xcrun {args[0]}: {e.strerror}")
    if done.returncode != 0:
        raise CheckError(f"xcrun {' '.join(args)} failed: {done.stderr.strip()}")
    return done.stdout


# ---------------------------------------------------------------- tool output

def parse_load_commands(text):
    """otool -l output -> {unit label: {"minos": [...], "frameworks": set()}}.

    A unit starts at a line with no indent that ends in ':' (a file, an archive member or one
    architecture of a universal file)."""
    units, unit, command, link_args = {}, None, None, []
    for line in text.splitlines():
        if line and not line[0].isspace() and line.endswith(":"):
            unit = units.setdefault(line[:-1], {"minos": [], "frameworks": set()})
            command = None
            continue
        words = line.split()
        if not words or unit is None:
            continue
        if words[0] == "cmd":
            command, link_args = words[1], []
        elif command == "LC_BUILD_VERSION" and words[0] == "minos":
            unit["minos"].append(words[1])
        elif command and command.startswith("LC_VERSION_MIN_") and words[0] == "version":
            unit["minos"].append(words[1])
        elif command in DYLIB_COMMANDS and words[0] == "name":
            match = re.search(r"/([^/]+)\.framework/", words[1])
            if match:
                unit["frameworks"].add(match.group(1))
        elif command == "LC_LINKER_OPTION" and words[0] == "string" and len(words) >= 3:
            link_args.append(words[2])
            if len(link_args) >= 2 and link_args[-2] in FRAMEWORK_FLAGS:
                unit["frameworks"].add(link_args[-1])
    return units


def parse_undefined(text, path):
    """nm -u output -> [(unit label, symbol name)], Obj-C class symbols reduced to the class name."""
    found, unit = [], path
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        if line.endswith(":"):
            label = line[:-1]
            unit = label if label.startswith(path) else f"{path}({label})"
            continue
        found.append((unit, symbol_name(line)))
    return found


def symbol_name(symbol):
    for prefix in OBJC_PREFIXES:
        if symbol.startswith(prefix):
            return symbol[len(prefix):]
    return symbol[1:] if symbol.startswith("_") else symbol


# ---------------------------------------------------------------- guards

class Findings:
    def __init__(self, policy):
        self.policy = policy
        self.violations = []
        self.allowed = set()

    def denied(self, unit, entry, what):
        if entry in self.policy["allowlist"]:
            self.allowed.add(entry)
        else:
            self.violations.append(f"{unit}: {what} is on the denylist ({entry})")


def check_binary(path, root, policy, findings, frameworks):
    """Returns how many minimum-OS values the binary carries."""
    minimum = policy["minimumOS"]
    framework_entries = {f: name for name, e in policy["denylist"].items() for f in e["frameworks"]}
    symbol_entries = {s: name for name, e in policy["denylist"].items() for s in e["symbols"]}
    minos_seen = 0
    for unit, info in parse_load_commands(run_tool(["otool", "-arch", "all", "-l", path], root)).items():
        for value in info["minos"]:
            minos_seen += 1
            if version(value) < version(minimum):
                findings.violations.append(f"{unit}: minimum OS {value} is below {minimum}")
        frameworks |= info["frameworks"]
        for framework in sorted(info["frameworks"] & framework_entries.keys()):
            findings.denied(unit, framework_entries[framework], f"framework {framework}")
    for unit, symbol in parse_undefined(run_tool(["nm", "-arch", "all", "-u", path], root), path):
        if symbol in symbol_entries:
            findings.denied(unit, symbol_entries[symbol], f"symbol {symbol}")
    return minos_seen


def check_plist(path, policy, findings):
    try:
        with open(path, "rb") as f:
            plist = plistlib.load(f)
    except (OSError, plistlib.InvalidFileException, ValueError) as e:
        raise CheckError(f"cannot read {path}: {e}")
    value = plist.get("MinimumOSVersion") if isinstance(plist, dict) else None
    if value is not None and version(str(value)) < version(policy["minimumOS"]):
        findings.violations.append(f"{path}: MinimumOSVersion {value} is below {policy['minimumOS']}")


def sdk_notice(platform, policy, frameworks, root):
    """Print the obsoleted-marked headers the policy has not reviewed, when the active SDK is newer."""
    sdk = SDK_NAMES[platform]
    active = run_tool(["--sdk", sdk, "--show-sdk-version"], root).strip()
    if version(active) <= version(policy["reviewedSdk"]):
        return
    sdk_path = run_tool(["--sdk", sdk, "--show-sdk-path"], root).strip()
    unreviewed = []
    for framework in sorted(frameworks):
        headers_dir = os.path.join(sdk_path, "System/Library/Frameworks", f"{framework}.framework", "Headers")
        for header in sorted(os.listdir(headers_dir)) if os.path.isdir(headers_dir) else []:
            name = f"{framework}/{header}"
            if name not in policy["reviewedHeaders"] and marks_obsoleted(os.path.join(headers_dir, header)):
                unreviewed.append(name)
    print(f"template-guards: notice: the active {sdk} SDK {active} is newer than the reviewed SDK "
          f"{policy['reviewedSdk']}; obsoleted-marked headers of linked frameworks not yet reviewed: "
          f"{', '.join(unreviewed) or 'none'}")


def marks_obsoleted(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return "API_OBSOLETED" in f.read()


def check(root, platform, policy_path):
    policy = load_policy(policy_path)
    if not os.path.isdir(root):
        raise CheckError(f"{root} is not a directory")
    root = os.path.abspath(root)
    binaries, plists = find_inputs(root)
    if not binaries:
        raise CheckError(f"no Mach-O file or static library under {root}")
    findings, frameworks, minos_seen = Findings(policy), set(), 0
    for path in binaries:
        minos_seen += check_binary(os.path.relpath(path, root), root, policy, findings, frameworks)
    if not minos_seen:
        raise CheckError("no minimum OS found in any binary; the otool output was not understood")
    for path in plists:
        check_plist(path, policy, findings)

    for violation in findings.violations:
        print(f"template-guards: violation: {violation}")
    for entry in sorted(findings.allowed):
        print(f"template-guards: allowed: {entry} ({policy['allowlist'][entry]})")
    print(f"template-guards: {len(binaries)} binaries and {len(plists)} Info.plist files checked, "
          f"{len(findings.violations)} violations")
    try:
        sdk_notice(platform, policy, frameworks, root)
    except (CheckError, OSError) as e:
        print(f"template-guards: notice skipped: {e}")
    return 1 if findings.violations else 0


# ---------------------------------------------------------------- selftest

SOURCES = {
    "clean.c": "int clean_value(void) { return 1; }\n",
    "main.c": "int main(void) { return 0; }\n",
    "accelerometer.c": "extern char OBJC_CLASS_$_UIAccelerometer;\n"
                       "void *accelerometer(void) { return &OBJC_CLASS_$_UIAccelerometer; }\n",
    "assets.m": "@import AssetsLibrary;\nid assets(void) { return [ALAssetsLibrary class]; }\n",
    "assets_import.m": "@import AssetsLibrary;\nint assets_import(void) { return 0; }\n",
}


class Planter:
    """Builds the selftest's binaries with the active Xcode's clang."""

    def __init__(self, work):
        self.work = work
        for name, text in SOURCES.items():
            with open(os.path.join(work, name), "w", encoding="utf-8") as f:
                f.write(text)

    def compile(self, source, min_os="15.0"):
        out = os.path.join(self.work, f"{source}.{min_os}.o")
        self.clang(["-c", source, "-o", out], min_os)
        return out

    def link(self, out, sources, frameworks=()):
        flags = [a for f in frameworks for a in ("-framework", f)]
        self.clang(sources + flags + ["-o", out], "15.0")

    def archive(self, out, objects):
        os.makedirs(os.path.dirname(out), exist_ok=True)
        run_tool(["libtool", "-static", "-o", out] + objects, self.work)

    def clang(self, args, min_os):
        run_tool(["--sdk", "iphoneos", "clang", "-target", f"arm64-apple-ios{min_os}", "-fmodules", "-w"] + args,
                 self.work)


def template_dir(base, planter, name, objects=(), app_sources=("main.c",), frameworks=(), plist_min=None):
    """A template-shaped dir: iphone/basic/template.app and libtemplate/libtemplate.a."""
    root = os.path.join(base, name)
    app = os.path.join(root, "iphone", "basic", "template.app")
    os.makedirs(app)
    planter.link(os.path.join(app, "template"), list(app_sources), frameworks)
    plist = {"CFBundleExecutable": "template"}
    if plist_min:
        plist["MinimumOSVersion"] = plist_min
    with open(os.path.join(app, "Info.plist"), "wb") as f:
        plistlib.dump(plist, f, fmt=plistlib.FMT_BINARY)
    if objects:
        planter.archive(os.path.join(root, "iphone", "basic", "libtemplate", "libtemplate.a"), list(objects))
    return root


def snapshot(root):
    return sorted((folder, name, os.lstat(os.path.join(folder, name)).st_mtime_ns)
                  for folder, dirs, files in os.walk(root) for name in dirs + files)


def write_policy(base, name, change):
    with open(DEFAULT_POLICY, encoding="utf-8") as f:
        policy = json.load(f)
    change(policy)
    path = os.path.join(base, name)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(policy, f)
    return path


def run_check(root, policy=DEFAULT_POLICY, env=None):
    done = subprocess.run(
        [sys.executable, os.path.abspath(__file__), "check", root, "--platform", "ios", "--policy", policy],
        capture_output=True, text=True, env=env)
    return done.returncode, done.stdout + done.stderr


def selftest_cases(base, planter):
    clean = planter.compile("clean.c")
    old = planter.compile("clean.c", "14.0")
    accelerometer = planter.compile("accelerometer.c")
    assets = planter.compile("assets.m")
    assets_import = planter.compile("assets_import.m")

    clean_root = template_dir(base, planter, "clean", [clean], plist_min="15.0")
    os.symlink("iphone", os.path.join(clean_root, "ipad"))
    os.symlink(".", os.path.join(clean_root, "iphone", "loop"))
    assets_root = template_dir(base, planter, "assets", [assets], ("main.c", "assets.m"), ["AssetsLibrary"])
    import_root = template_dir(base, planter, "assets-import", [assets_import], frameworks=["AssetsLibrary"])
    unreadable_root = template_dir(base, planter, "unreadable", [clean])
    unreadable_lib = os.path.join(unreadable_root, "iphone", "basic", "libtemplate", "libtemplate.a")
    os.chmod(unreadable_lib, 0)
    unreadable = run_check(unreadable_root)
    os.chmod(unreadable_lib, 0o644)
    os.makedirs(os.path.join(base, "empty"))

    no_allowlist = write_policy(base, "no-allowlist.json", lambda p: p.update(allowlist={}))
    old_review = write_policy(base, "old-review.json", lambda p: p.update(reviewedSdk="1.0", reviewedHeaders=[]))
    bad_policy = write_policy(base, "bad.json", lambda p: p.update(allowlist={"Missing": "no such entry"}))
    no_tools = dict(os.environ, PATH=os.path.join(base, "no-such-dir"))

    before = snapshot(clean_root)
    clean_run = run_check(clean_root)
    unchanged = (clean_run[0], "dir unchanged" if snapshot(clean_root) == before else "dir changed")

    return [
        ("clean template with symlinks and a symlink loop passes, each binary checked once", clean_run, 0,
         "2 binaries and 1 Info.plist files checked, 0 violations"),
        ("check writes nothing in the checked dir", unchanged, 0, "dir unchanged"),
        ("static library member with minimum OS 14.0 fails",
         run_check(template_dir(base, planter, "old-member", [old])), 1, "minimum OS 14.0"),
        ("Info.plist MinimumOSVersion 14.0 fails",
         run_check(template_dir(base, planter, "old-plist", [clean], plist_min="14.0")), 1, "MinimumOSVersion 14.0"),
        ("UIAccelerometer reference fails",
         run_check(template_dir(base, planter, "accelerometer", [accelerometer])), 1, "symbol UIAccelerometer"),
        ("AssetsLibrary link and reference pass through the allowlist", run_check(assets_root), 0,
         "allowed: AssetsLibrary"),
        ("AssetsLibrary link fails without its allowlist entry", run_check(import_root, no_allowlist), 1,
         "framework AssetsLibrary"),
        ("newer-SDK notice does not change a pass", run_check(assets_root, old_review), 0,
         "AssetsLibrary/ALAssetsLibrary.h"),
        ("newer-SDK notice does not change a failure",
         run_check(template_dir(base, planter, "accelerometer-notice", [accelerometer]), old_review), 1, "notice:"),
        ("empty dir cannot be checked", run_check(os.path.join(base, "empty")), 2, "no Mach-O file"),
        ("unreadable library cannot be checked", unreadable, 2, "cannot read"),
        ("missing xcrun cannot be checked", run_check(clean_root, env=no_tools), 2, "cannot run xcrun"),
        ("allowlist entry missing from the denylist cannot be checked", run_check(clean_root, bad_policy), 2,
         "not on the denylist"),
    ]


def selftest():
    base = tempfile.mkdtemp(prefix="template-guards-")
    try:
        failures = 0
        for title, (code, output), want_code, want_text in selftest_cases(base, Planter(base)):
            ok = code == want_code and want_text in output
            failures += not ok
            print(f"{'ok  ' if ok else 'FAIL'} {title} (exit {code})")
            if not ok:
                print(f"     wanted exit {want_code} and {want_text!r}; output:\n{output}")
        print(f"template-guards selftest: {failures} failed")
        return 1 if failures else 0
    finally:
        shutil.rmtree(base)


# ---------------------------------------------------------------- main

def main(argv):
    parser = argparse.ArgumentParser(prog="template-guards", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)
    check_mode = modes.add_parser("check")
    check_mode.add_argument("dir")
    check_mode.add_argument("--platform", choices=sorted(SDK_NAMES), required=True)
    check_mode.add_argument("--policy", default=DEFAULT_POLICY)
    modes.add_parser("selftest")
    args = parser.parse_args(argv)
    if args.mode == "selftest":
        return selftest()
    return check(args.dir, args.platform, args.policy)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except CheckError as e:
        print(f"template-guards: cannot check: {e}", file=sys.stderr)
        sys.exit(2)
    except Exception as e:
        print(f"template-guards: cannot check: unexpected {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(2)
