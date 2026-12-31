#!/usr/bin/env python3
"""component-lists-check: fail when a component list in sdk/components/ no longer says what its build holds.

Each list is a CycloneDX JSON file, sdk/components/<platform>.cdx.json, kept by hand. Its metadata has one or
more `corona:build-files` properties, globs of the build files it covers. Each component has a version, a
`corona:version-file` property, the file that states that version, a `corona:version-text` property, the words that
state it there with {version} in its place, and one `corona:folder` property per external/ folder it covers.

Modes:

    check [--root DIR]  check every list in DIR/sdk/components (default: the tree this script is in):
                        - each component's version stands, as a whole version, in its version text in its
                          version file: the same number elsewhere in that file does not count;
                        - each external/ folder that a build file uses, and that the tree holds, is covered by
                          a component of the same list;
                        - each folder a component covers is used by a build file of its list.
                        A version file inside a submodule that is not checked out is listed as not checked.
                        Each failure names the file and, where there is one, the line.
    submodules [--root DIR]
                        print the submodule folders that hold a version file, one per line, so that CI can
                        check them out before `check`.
    selftest            copy the inputs of this tree into a temporary dir, check that the copy passes, then
                        break one copy per rule and check that each fails naming its file, and that an
                        unreadable or missing input cannot be checked.

Exit: 0 every rule passed, 1 a rule failed (each failure listed) or a selftest case failed,
2 cannot check (no list, an unreadable or malformed input).
"""

import argparse
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

DEFAULT_ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
LISTS = "sdk/components"
GITMODULES = ".gitmodules"
BUILD_FILES = "corona:build-files"
VERSION_FILE = "corona:version-file"
VERSION_TEXT = "corona:version-text"
VERSION_MARK = "{version}"
FOLDER = "corona:folder"

EXTERNAL_PATH = re.compile(r"(?<![\w.-])external/[^\s\"'()\\;:<]*")
SUBMODULE_PATH = re.compile(r"^\s*path\s*=\s*(\S+)\s*$")


class CheckError(Exception):
    pass


def read_text(root, path):
    try:
        with open(os.path.join(root, path), encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError as e:
        raise CheckError(f"cannot read {path}: {e.strerror}")


def where(path, line=None):
    return f"{path}:{line}" if line else path


def stated_version(text, version):
    """The version text with this version in it, any run of spaces, and nothing that extends the version."""
    before, after = (r"\s+".join(map(re.escape, re.split(r"\s+", part))) for part in text.split(VERSION_MARK))
    return re.compile(rf"{before}(?<![0-9A-Za-z.]){re.escape(version)}(?![0-9A-Za-z]|\.[0-9]){after}")


def properties(item, name):
    return [p.get("value") for p in item.get("properties", []) if p.get("name") == name]


# ---------------------------------------------------------------- inputs

def list_files(root):
    paths = sorted(glob.glob(os.path.join(root, LISTS, "*.cdx.json")))
    if not paths:
        raise CheckError(f"no component list in {LISTS}")
    return [os.path.relpath(p, root) for p in paths]


def load_list(root, path):
    try:
        bom = json.loads(read_text(root, path))
    except json.JSONDecodeError as e:
        raise CheckError(f"{where(path, e.lineno)}: not JSON: {e.msg}")
    if not isinstance(bom, dict) or bom.get("bomFormat") != "CycloneDX" or not isinstance(bom.get("components"), list):
        raise CheckError(f"{path}: not a CycloneDX list with components")
    return bom


def submodules(root):
    """The submodule folders .gitmodules names."""
    if not os.path.exists(os.path.join(root, GITMODULES)):
        return []
    return [m.group(1) for line in read_text(root, GITMODULES).splitlines() for m in [SUBMODULE_PATH.match(line)] if m]


def submodule_of(path, folders):
    return next((f for f in folders if path.startswith(f + "/")), None)


def checked_out(root, folder):
    full = os.path.join(root, folder)
    return os.path.isdir(full) and bool(os.listdir(full))


def build_files(root, path, bom):
    patterns = properties(bom.get("metadata", {}), BUILD_FILES)
    if not patterns:
        raise CheckError(f"{path}: no {BUILD_FILES} property in its metadata")
    found = []
    for pattern in patterns:
        matches = sorted(glob.glob(os.path.join(root, pattern)))
        if not matches:
            raise CheckError(f"{path}: {BUILD_FILES} {pattern} matches no file")
        found += [os.path.relpath(m, root) for m in matches]
    return found


def used_folders(root, files):
    """{external/<folder>: first file:line using it}, with each path's .. resolved; a \\ separates as a / does."""
    used = {}
    for path in files:
        for n, line in enumerate(read_text(root, path).splitlines(), 1):
            for match in EXTERNAL_PATH.finditer(line.replace("\\", "/")):
                parts = os.path.normpath(match.group(0)).split(os.sep)
                if len(parts) >= 2 and parts[0] == "external":
                    used.setdefault(f"external/{parts[1]}", where(path, n))
    return used


# ---------------------------------------------------------------- rules

def check_versions(root, path, bom, folders):
    failures, skipped = [], []
    for component in bom["components"]:
        name, version = component.get("name", "?"), component.get("version")
        files = properties(component, VERSION_FILE)
        texts = properties(component, VERSION_TEXT)
        if not version or len(files) != 1 or len(texts) != 1 or texts[0].count(VERSION_MARK) != 1:
            failures.append(f"{path}: {name} needs a version, one {VERSION_FILE} and one {VERSION_TEXT} "
                            f"with one {VERSION_MARK}")
            continue
        file = files[0]
        submodule = submodule_of(file, folders)
        if submodule and not checked_out(root, submodule):
            skipped.append(f"{path}: {name} {version}: {file} is in {submodule}, which is not checked out")
            continue
        if not os.path.isfile(os.path.join(root, file)):
            failures.append(f"{path}: {name} names {file}, which is not there")
        elif not stated_version(texts[0], version).search(read_text(root, file)):
            failures.append(f"{path}: {name} {version}, which {file} does not state")
    return failures, skipped


def check_folders(root, path, bom):
    covered = {folder: component.get("name", "?")
               for component in bom["components"] for folder in properties(component, FOLDER)}
    used = used_folders(root, build_files(root, path, bom))
    failures = [f"{place}: uses {folder}, which no component of {path} covers"
                for folder, place in sorted(used.items())
                if folder not in covered and os.path.isdir(os.path.join(root, folder))]
    failures += [f"{path}: {name} covers {folder}, which no build file of the list uses"
                 for folder, name in sorted(covered.items()) if folder not in used]
    return failures


def check(root):
    folders = submodules(root)
    failures, skipped = [], []
    for path in list_files(root):
        bom = load_list(root, path)
        version_failures, version_skipped = check_versions(root, path, bom, folders)
        failures += version_failures + check_folders(root, path, bom)
        skipped += version_skipped
    for line in skipped:
        print(f"component-lists-check: not checked: {line}")
    for failure in failures:
        print(f"component-lists-check: {failure}")
    print(f"component-lists-check: {len(failures)} failures, {len(skipped)} not checked")
    return 1 if failures else 0


def needed_submodules(root):
    folders = submodules(root)
    needed = {submodule_of(file, folders)
              for path in list_files(root) for component in load_list(root, path)["components"]
              for file in properties(component, VERSION_FILE)}
    for folder in sorted(needed - {None}):
        print(folder)
    return 0


# ---------------------------------------------------------------- selftest

def copy_inputs(source, base, name):
    """A copy of the files the check reads, under base/name; submodule folders stay empty."""
    root = os.path.join(base, name)
    folders = submodules(source)
    paths = [GITMODULES] + list_files(source)
    for path in list_files(source):
        bom = load_list(source, path)
        paths += build_files(source, path, bom)
        paths += [file for component in bom["components"] for file in properties(component, VERSION_FILE)
                  if not submodule_of(file, folders)]
        for folder in used_folders(source, build_files(source, path, bom)):
            if os.path.isdir(os.path.join(source, folder)):
                os.makedirs(os.path.join(root, folder), exist_ok=True)
    for path in paths:
        os.makedirs(os.path.dirname(os.path.join(root, path)), exist_ok=True)
        shutil.copy2(os.path.join(source, path), os.path.join(root, path))
    return root


def edit(root, path, old, new):
    full = os.path.join(root, path)
    with open(full, encoding="utf-8") as f:
        text = f.read()
    if old not in text:
        raise CheckError(f"selftest: {path} has no {old!r} to change")
    with open(full, "w", encoding="utf-8") as f:
        f.write(text.replace(old, new, 1))


def write(root, path, text):
    os.makedirs(os.path.dirname(os.path.join(root, path)), exist_ok=True)
    with open(os.path.join(root, path), "w", encoding="utf-8") as f:
        f.write(text)


def run_check(root):
    done = subprocess.run([sys.executable, os.path.abspath(__file__), "check", "--root", root],
                          capture_output=True, text=True)
    return done.returncode, done.stdout + done.stderr


def selftest_cases(source, base):
    html5 = f"{LISTS}/html5.cdx.json"
    z_make = "platform/emscripten/gmake/z.make"
    z_include = "-I../../../external/zlib-1.4"
    lfs = "external/luafilesystem/src/lfs.c"

    def case(title, name, path, old, new, want_code, want_text, folder=None):
        root = copy_inputs(source, base, name)
        if folder:
            os.makedirs(os.path.join(root, folder))
        edit(root, path, old, new)
        return title, run_check(root), want_code, want_text

    linked = copy_inputs(source, base, "symlink")
    os.symlink("zlib-1.4", os.path.join(linked, "external", "zlib"))
    edit(linked, z_make, z_include, f"{z_include} -I../../../external/zlib")

    lfs_ok = copy_inputs(source, base, "submodule")
    write(lfs_ok, lfs, 'lua_pushliteral (L, "LuaFileSystem 1.5.0");\n')
    lfs_other = copy_inputs(source, base, "submodule-version")
    write(lfs_other, lfs, 'lua_pushliteral (L, "LuaFileSystem 1.9.0");\n')
    lfs_gone = copy_inputs(source, base, "submodule-file")
    write(lfs_gone, "external/luafilesystem/README", "")

    unreadable = copy_inputs(source, base, "unreadable")
    os.chmod(os.path.join(unreadable, z_make), 0)
    unreadable_run = run_check(unreadable)
    os.chmod(os.path.join(unreadable, z_make), 0o644)
    no_list = copy_inputs(source, base, "no-list")
    for path in list_files(no_list):
        os.remove(os.path.join(no_list, path))

    return [
        ("the tree's inputs pass", run_check(copy_inputs(source, base, "clean")), 0, "0 failures"),
        ("a checked-out submodule with the listed version passes", run_check(lfs_ok), 0, "0 failures"),
        case("a wrong version fails", "version", html5, '"version": "1.4"', '"version": "1.3.2"',
             1, f"{html5}: zlib 1.3.2, which external/zlib-1.4/zlib.h does not state"),
        case("a version that the file names elsewhere fails", "elsewhere", html5, '"version": "1.4"', '"version": "1.3"',
             1, f"{html5}: zlib 1.3, which external/zlib-1.4/zlib.h does not state"),
        case("a component without its version text fails", "no-text", html5, '#define ZLIB_VERSION \\"{version}\\"',
             "1.4", 1, f"{html5}: zlib needs a version"),
        case("a version that only starts the stated one fails", "prefix", html5, '"version": "0.10"',
             '"version": "0.1"', 1, f"{html5}: LPeg 0.1, which external/lpeg/lpeg.c does not state"),
        ("a checked-out submodule with another version fails", run_check(lfs_other), 1,
         f"{html5}: LuaFileSystem 1.5.0, which {lfs} does not state"),
        ("a checked-out submodule without the version file fails", run_check(lfs_gone), 1,
         f"{html5}: LuaFileSystem names {lfs}, which is not there"),
        case("a version file that is not there fails", "version-file", html5,
             "external/zlib-1.4/zlib.h", "external/zlib-1.4/zlib-gone.h", 1, "names external/zlib-1.4/zlib-gone.h"),
        case("an unlisted folder fails", "unlisted", z_make, z_include, f"{z_include} -I../../../external/newlib",
             1, f"{z_make}:29: uses external/newlib, which no component", "external/newlib"),
        case("an unlisted folder reached with .. after a listed one fails", "dotdot", z_make, z_include,
             f"{z_include} -I../../../external/zlib-1.4/../newlib", 1,
             f"{z_make}:29: uses external/newlib, which no component", "external/newlib"),
        case("an unlisted folder written with backslashes in an XML element, as Visual Studio does, fails", "backslash",
             z_make, z_include, rf"{z_include} <Dir>..\..\external\newlib</Dir>", 1,
             f"{z_make}:29: uses external/newlib, which no component", "external/newlib"),
        ("a symlink to a listed folder, under a name of its own, fails", run_check(linked), 1,
         f"{z_make}:29: uses external/zlib, which no component"),
        case("a covered folder that no build file uses fails", "unused", html5,
             '"value": "external/zlib-1.4" }', '"value": "external/zlib-1.4" },\n'
             '        { "name": "corona:folder", "value": "external/zlib123" }', 1,
             "zlib covers external/zlib123, which no build file of the list uses"),
        ("an unreadable build file cannot be checked", unreadable_run, 2, f"cannot read {z_make}"),
        case("a list that is not JSON cannot be checked", "not-json", html5, "{", "", 2, f"{html5}:"),
        ("no list cannot be checked", run_check(no_list), 2, f"no component list in {LISTS}"),
    ]


def selftest():
    base = tempfile.mkdtemp(prefix="component-lists-check-")
    try:
        failures = 0
        for title, (code, output), want_code, want_text in selftest_cases(DEFAULT_ROOT, base):
            ok = code == want_code and want_text in output
            failures += not ok
            print(f"{'ok  ' if ok else 'FAIL'} {title} (exit {code})")
            if not ok:
                print(f"     wanted exit {want_code} and {want_text!r}; output:\n{output}")
        print(f"component-lists-check selftest: {failures} failed")
        return 1 if failures else 0
    finally:
        shutil.rmtree(base)


# ---------------------------------------------------------------- main

def main(argv):
    parser = argparse.ArgumentParser(prog="component-lists-check", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)
    for mode in ("check", "submodules"):
        modes.add_parser(mode).add_argument("--root", default=DEFAULT_ROOT)
    modes.add_parser("selftest")
    args = parser.parse_args(argv)
    if args.mode == "selftest":
        return selftest()
    if args.mode == "submodules":
        return needed_submodules(args.root)
    return check(args.root)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except CheckError as e:
        print(f"component-lists-check: cannot check: {e}", file=sys.stderr)
        sys.exit(2)
    except Exception as e:
        print(f"component-lists-check: cannot check: unexpected {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(2)
