#!/usr/bin/env python3
"""toolchain-check: fail when the build's toolchain or its downloads drift from .github/pins/downloads.txt.

Modes:

    check [--root DIR]  check the source tree at DIR (default: the tree this script is in):
                        - platform/android: the Android Gradle Plugin version in build.gradle.kts,
                          the wrapper's distributionUrl and distributionSha256Sum, and the sha256 of
                          gradle-wrapper.jar agree with the manifest's record rows;
                        - bundle-jdk.sh: each Java row it fetches is a file row of the manifest, and
                          the rows share one version;
                        - setup-emscripten.sh: each row it fetches is a file row of the manifest;
                        - .github/workflows/*.yml: every `uses:` names a full 40-hex commit SHA, and
                          no line runs curl or wget, except a POST whose first URL is one of the
                          chat services in CHAT_POSTS, with no output file and no second curl or
                          wget (downloads go through fetch-pinned.sh);
                        - .github/workflows/*.yml: a checkout of another repository (`repository:`)
                          names a full commit SHA in its `ref:`;
                        - platform/android/gradle/verification-metadata.xml, which turns on Gradle's
                          dependency verification, is there;
                        - no Gradle file under platform/android calls jcenter();
                        - the app template tasks of platform/android/app/build.gradle.kts cannot
                          copy gradle/verification-metadata.xml (a from() of the source tree with
                          no include, or with an include that matches the file, fails).
                        Each failure names the file and, where there is one, the line.
    selftest            copy the inputs of this tree into a temporary dir, check that the copy
                        passes, then break one copy per rule and check that each fails naming its
                        file, and that a missing or unreadable input cannot be checked. Then do
                        the same on a copy with other plugin, Gradle and Java versions.

Exit: 0 every rule passed, 1 a rule failed (each failure listed) or a selftest case failed,
2 cannot check (a missing or unreadable input, a line the check needs not found).
"""

import argparse
import glob
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile

DEFAULT_ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
MANIFEST = ".github/pins/downloads.txt"
BUNDLE_JDK = ".github/scripts/bundle-jdk.sh"
SETUP_EMSCRIPTEN = ".github/scripts/setup-emscripten.sh"
WORKFLOWS = ".github/workflows"
ANDROID = "platform/android"
ROOT_GRADLE = f"{ANDROID}/build.gradle.kts"
WRAPPER_PROPERTIES = f"{ANDROID}/gradle/wrapper/gradle-wrapper.properties"
WRAPPER_JAR = f"{ANDROID}/gradle/wrapper/gradle-wrapper.jar"
APP_GRADLE = f"{ANDROID}/app/build.gradle.kts"
VERIFICATION_FILE = f"{ANDROID}/gradle/verification-metadata.xml"
TEMPLATE_TASKS = ("exportCoronaAppTemplate", "exportToNativeAppTemplate")
# Gradle's folders for build output and caches; never part of the source tree.
SKIPPED_DIRS = {"build", ".gradle", ".cxx", ".idea"}

# The only curl/wget lines allowed: build notices posted to chat services (Discord's address is a secret).
CHAT_POSTS = (
    "https://maker.ifttt.com/trigger/",
    "https://slack.com/api/chat.postMessage",
    '"$DISCORD_WEBHOOK_BUILDS"',
)

AGP_LINE = re.compile(r'classpath\("com\.android\.tools\.build:gradle:([^"]+)"\)')
USES_LINE = re.compile(r"^\s*(?:-\s+)?uses:\s*(.*?)\s*$")
PINNED_ACTION = re.compile(r"^[^@\s]+@[0-9a-f]{40}$")
REPOSITORY_LINE = re.compile(r"^(\s*)repository:\s*\S")
PINNED_REF = re.compile(r"^ref:\s*['\"]?[0-9a-f]{40}['\"]?\s*(?:#.*)?$")
FETCH_COMMAND = re.compile(r"\b(curl|wget)\b")
URL_START = re.compile(r"https?://")
OUTPUT_OPTION = re.compile(r"(?<!\S)(-[A-Za-z]*[oO]|--output|--remote-name)")
JCENTER = re.compile(r"\bjcenter\s*\(")
ROWS_LINE = re.compile(r'^ROWS="([^"]*)"')
TASK_START = re.compile(r'tasks\.register<\w+>\("(\w+)"\)')
FROM_BLOCK = re.compile(r"\bfrom\((.+)\)\s*\{\s*$")
INCLUDE_CALL = re.compile(r"\binclude\(([^)]*)\)")
STRING = re.compile(r'"((?:[^"\\]|\\.)*)"')


class CheckError(Exception):
    pass


def read_lines(root, path):
    try:
        with open(os.path.join(root, path), encoding="utf-8") as f:
            return f.read().splitlines()
    except (OSError, UnicodeDecodeError) as e:
        raise CheckError(f"cannot read {path}: {getattr(e, 'strerror', None) or e}")


def where(path, line=None):
    return f"{path}:{line}" if line else path


# ---------------------------------------------------------------- manifest

def load_manifest(root):
    """name -> {kind, algorithm, hash, url, version, line}."""
    rows = {}
    for n, raw in enumerate(read_lines(root, MANIFEST), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        fields = line.split()
        if len(fields) != 6:
            raise CheckError(f"{MANIFEST}:{n}: expected six fields")
        name = fields[0]
        if name in rows:
            raise CheckError(f"{MANIFEST}:{n}: {name} is listed twice")
        rows[name] = dict(zip(("kind", "algorithm", "hash", "url", "version"), fields[1:]), line=n)
    return rows


def manifest_row(rows, name, kind):
    row = rows.get(name)
    if row is None or row["kind"] != kind:
        raise CheckError(f"{MANIFEST}: no {kind} row named {name}")
    return row


# ---------------------------------------------------------------- rules

def check_android_plugin(root, rows):
    want = manifest_row(rows, "android-gradle-plugin", "record")["version"]
    for n, line in enumerate(read_lines(root, ROOT_GRADLE), 1):
        match = AGP_LINE.search(line)
        if match:
            if match.group(1) != want:
                return [f"{where(ROOT_GRADLE, n)}: Android Gradle Plugin {match.group(1)}, the manifest says {want}"]
            return []
    raise CheckError(f"{ROOT_GRADLE}: no com.android.tools.build:gradle classpath line")


def check_wrapper(root, rows):
    distribution = manifest_row(rows, "gradle-distribution", "record")
    properties = {}
    for n, line in enumerate(read_lines(root, WRAPPER_PROPERTIES), 1):
        key, sep, value = line.partition("=")
        if sep and not key.lstrip().startswith("#"):
            properties[key.strip()] = (value.strip().replace("\\:", ":"), n)
    failures = []
    for key, want in (("distributionUrl", distribution["url"]), ("distributionSha256Sum", distribution["hash"])):
        if key not in properties:
            failures.append(f"{WRAPPER_PROPERTIES}: no {key}, the manifest says {want}")
            continue
        value, n = properties[key]
        if value != want:
            failures.append(f"{where(WRAPPER_PROPERTIES, n)}: {key} {value}, the manifest says {want}")

    want_jar = manifest_row(rows, "gradle-wrapper.jar", "record")["hash"]
    try:
        with open(os.path.join(root, WRAPPER_JAR), "rb") as f:
            jar = hashlib.sha256(f.read()).hexdigest()
    except OSError as e:
        raise CheckError(f"cannot read {WRAPPER_JAR}: {e.strerror}")
    if jar != want_jar:
        failures.append(f"{WRAPPER_JAR}: sha256 {jar}, the manifest says {want_jar}")
    return failures


def fetched_rows(root, script, rows):
    """The ROWS="..." line of script: its line number, the names it lists, and a failure per name that is not a
    file row of the manifest."""
    for n, line in enumerate(read_lines(root, script), 1):
        match = ROWS_LINE.match(line)
        if not match:
            continue
        names = match.group(1).split()
        if not names:
            raise CheckError(f"{where(script, n)}: ROWS names no row")
        return n, names, [f"{where(script, n)}: {name} is not a file row of {MANIFEST}"
                          for name in names if rows.get(name, {}).get("kind") != "file"]
    raise CheckError(f"{script}: no ROWS=\"...\" line naming the rows it fetches")


def check_java(root, rows):
    n, names, failures = fetched_rows(root, BUNDLE_JDK, rows)
    versions = sorted({rows[name]["version"] for name in names if name in rows})
    if len(versions) > 1:
        failures.append(f"{where(BUNDLE_JDK, n)}: the Java rows it merges have different versions in "
                        f"{MANIFEST}: {', '.join(versions)}")
    return failures


def check_emscripten(root, rows):
    return fetched_rows(root, SETUP_EMSCRIPTEN, rows)[2]


def workflow_files(root):
    paths = sorted(glob.glob(os.path.join(root, WORKFLOWS, "*.yml")))
    if not paths:
        raise CheckError(f"no workflow under {WORKFLOWS}")
    return [os.path.relpath(p, root) for p in paths]


def chat_post(line, fetch):
    """A curl that only posts to a chat service: its first URL is a CHAT_POSTS target, it writes no file."""
    url = URL_START.search(line, fetch.end())
    starts = [url.start()] if url else []
    starts += [i for i in (line.find(target, fetch.end()) for target in CHAT_POSTS) if i >= 0]
    return ("-X POST" in line and bool(starts) and line.startswith(CHAT_POSTS, min(starts))
            and not OUTPUT_OPTION.search(line) and len(FETCH_COMMAND.findall(line)) == 1)


def sibling_lines(lines, index, indent):
    """The lines of the YAML mapping that holds lines[index], whose keys start at column indent."""
    def inside(line):
        return not line.strip() or len(line) - len(line.lstrip()) >= indent

    first, last = index, index
    while first > 0 and inside(lines[first - 1]):
        first -= 1
    while last + 1 < len(lines) and inside(lines[last + 1]):
        last += 1
    return [line[indent:] for line in lines[first:last + 1]]


def check_workflows(root):
    failures = []
    for path in workflow_files(root):
        lines = read_lines(root, path)
        for n, line in enumerate(lines, 1):
            if line.lstrip().startswith("#"):
                continue
            repository = REPOSITORY_LINE.match(line)
            if repository and not any(PINNED_REF.match(sibling)
                                      for sibling in sibling_lines(lines, n - 1, len(repository.group(1)))):
                failures.append(f"{where(path, n)}: checks out {line.split(':', 1)[1].strip()} without a full "
                                f"commit SHA in ref:")
            uses = USES_LINE.match(line)
            if uses:
                action = uses.group(1).split(" #")[0].strip().strip("'\"")
                if not PINNED_ACTION.match(action):
                    failures.append(f"{where(path, n)}: uses {action}, not a full commit SHA")
            fetch = FETCH_COMMAND.search(line)
            if fetch and not chat_post(line, fetch):
                failures.append(f"{where(path, n)}: runs {fetch.group(1)}; fetch files with "
                                f".github/scripts/fetch-pinned.sh")
    return failures


def check_verification_file(root):
    if os.path.isfile(os.path.join(root, VERIFICATION_FILE)):
        return []
    return [f"{VERIFICATION_FILE}: missing, so Gradle would check no library of the engine's Android build"]


def gradle_files(root):
    found = []
    for folder, dirs, files in os.walk(os.path.join(root, ANDROID), onerror=walk_error):
        dirs[:] = sorted(d for d in dirs if d not in SKIPPED_DIRS)
        found += [os.path.relpath(os.path.join(folder, f), root) for f in sorted(files)
                  if f.endswith((".gradle", ".gradle.kts"))]
    if not found:
        raise CheckError(f"no Gradle file under {ANDROID}")
    return found


def walk_error(error):
    raise CheckError(f"cannot read {error.filename}: {error.strerror}")


def check_jcenter(root):
    return [f"{where(path, n)}: calls jcenter()"
            for path in gradle_files(root)
            for n, line in enumerate(read_lines(root, path), 1)
            if JCENTER.search(line.split("//")[0])]


def task_blocks(lines):
    """{task name: [(line number, text)]} for each tasks.register<...>("name") block."""
    blocks, name, depth, opened = {}, None, 0, False
    for n, line in enumerate(lines, 1):
        if name is None:
            match = TASK_START.search(line)
            if not match:
                continue
            name, depth, opened = match.group(1), 0, False
            blocks[name] = []
        blocks[name].append((n, line))
        depth += line.count("{") - line.count("}")
        opened = opened or "{" in line
        if opened and depth <= 0:
            name = None
    return blocks


def from_dir(expression):
    """The folder a from(...) copies, relative to the source tree's root, or None when it is outside the tree."""
    expression = expression.strip()
    text = STRING.fullmatch(expression)
    value = text.group(1) if text else expression
    value = value.replace("${rootDir}", "$rootDir").replace("${projectDir}", "$projectDir")
    for variable, folder in (("rootDir", ANDROID), ("projectDir", f"{ANDROID}/app")):
        if value == variable or value.startswith(f"${variable}"):
            rest = value[len(variable) + (0 if value == variable else 1):]
            return os.path.normpath(folder + rest)
    return None


def glob_matches(pattern, path):
    """Gradle's (Ant's) pattern rules: ** any folders, * and ? within one name, a trailing / means /**."""
    if pattern.endswith("/"):
        pattern += "**"
    regex = ""
    i = 0
    while i < len(pattern):
        if pattern.startswith("**/", i):
            regex, i = regex + "(?:.*/)?", i + 3
        elif pattern.startswith("**", i):
            regex, i = regex + ".*", i + 2
        elif pattern[i] == "*":
            regex, i = regex + "[^/]*", i + 1
        elif pattern[i] == "?":
            regex, i = regex + "[^/]", i + 1
        else:
            regex, i = regex + re.escape(pattern[i]), i + 1
    return re.fullmatch(regex, path) is not None


def check_template(root):
    blocks = task_blocks(read_lines(root, APP_GRADLE))
    failures = []
    for task in TEMPLATE_TASKS:
        if task not in blocks:
            raise CheckError(f"{APP_GRADLE}: no task {task}")
        lines, i = blocks[task], 0
        while i < len(lines):
            n, line = lines[i]
            match = FROM_BLOCK.search(line)
            i += 1
            folder = match and from_dir(match.group(1))
            if not folder:
                continue
            depth, includes = 1, []
            while i < len(lines) and depth > 0:
                at, text = lines[i]
                includes += [(at, s) for call in INCLUDE_CALL.findall(text) for s in STRING.findall(call)]
                depth += text.count("{") - text.count("}")
                i += 1
            inside = os.path.relpath(VERIFICATION_FILE, folder)
            if inside.startswith(".."):
                continue
            if not includes:
                failures.append(f"{where(APP_GRADLE, n)}: {task} copies {folder} with no include(), so the "
                                f"template would carry {VERIFICATION_FILE}")
            failures += [f"{where(APP_GRADLE, at)}: {task} includes \"{p}\", which carries {VERIFICATION_FILE}"
                         for at, p in includes if glob_matches(p, inside)]
    return failures


def check(root):
    rows = load_manifest(root)
    failures = (check_android_plugin(root, rows) + check_wrapper(root, rows) + check_java(root, rows)
                + check_emscripten(root, rows) + check_workflows(root) + check_verification_file(root)
                + check_jcenter(root) + check_template(root))
    for failure in failures:
        print(f"toolchain-check: {failure}")
    print(f"toolchain-check: {len(failures)} failures")
    return 1 if failures else 0


# ---------------------------------------------------------------- selftest

def copy_inputs(source, base, name):
    """A copy of the files the check reads, under base/name."""
    root = os.path.join(base, name)
    paths = [MANIFEST, BUNDLE_JDK, SETUP_EMSCRIPTEN, WRAPPER_PROPERTIES, WRAPPER_JAR, VERIFICATION_FILE]
    paths += workflow_files(source) + gradle_files(source)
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


def line_of(root, path, text):
    for n, line in enumerate(read_lines(root, path), 1):
        if text in line:
            return f"{path}:{n}:"
    raise CheckError(f"selftest: {path} has no {text!r}")


def run_check(root):
    done = subprocess.run([sys.executable, os.path.abspath(__file__), "check", "--root", root],
                          capture_output=True, text=True)
    return done.returncode, done.stdout + done.stderr


def broken(source, base, name, path, old, new, marker, place=None):
    """Check a copy with one edit; return the result and the file:line the failure must name."""
    root = copy_inputs(source, base, name)
    edit(root, path, old, new)
    return run_check(root), line_of(root, place or path, marker)


def selftest_cases(source, base):
    rows = load_manifest(source)
    agp = rows["android-gradle-plugin"]["version"]
    gradle_sum = rows["gradle-distribution"]["hash"]
    gradle_zip = rows["gradle-distribution"]["url"].rsplit("/", 1)[-1]
    java = rows["temurin-jdk-mac-x64"]

    clean = copy_inputs(source, base, "clean")
    os.symlink(".", os.path.join(clean, ANDROID, "loop"))
    os.symlink("..", os.path.join(clean, ANDROID, "app", "up"))

    def case(title, name, path, old, new, marker, place=None):
        result, at = broken(source, base, name, path, old, new, marker, place)
        return title, result, 1, at

    jar = copy_inputs(source, base, "jar")
    with open(os.path.join(jar, WRAPPER_JAR), "ab") as f:
        f.write(b"\0")

    unreadable = copy_inputs(source, base, "unreadable")
    unreadable_workflow = os.path.join(unreadable, WORKFLOWS, "build.yml")
    os.chmod(unreadable_workflow, 0)
    unreadable_run = run_check(unreadable)
    os.chmod(unreadable_workflow, 0o644)
    no_manifest = copy_inputs(source, base, "no-manifest")
    os.remove(os.path.join(no_manifest, MANIFEST))
    no_verification = copy_inputs(source, base, "no-verification")
    os.remove(os.path.join(no_verification, VERIFICATION_FILE))
    samples = "repository: coronalabs/samples-coronasdk"

    return [
        ("the tree's inputs pass, symlink loops under platform/android skipped", run_check(clean), 0, "0 failures"),
        case("another Android Gradle Plugin version fails", "agp", ROOT_GRADLE,
             f"gradle:{agp}\"", "gradle:8.0.0\"", "gradle:8.0.0"),
        case("another Gradle distribution fails", "gradle", WRAPPER_PROPERTIES,
             gradle_zip, "gradle-0.0-bin.zip", "gradle-0.0-bin.zip"),
        case("another distributionSha256Sum fails", "sum", WRAPPER_PROPERTIES,
             f"distributionSha256Sum={gradle_sum}", f"distributionSha256Sum={'0' * 64}", "0" * 64),
        ("a changed wrapper jar fails", run_check(jar), 1, f"{WRAPPER_JAR}: sha256"),
        case("a Java row bundle-jdk.sh fetches missing from the manifest fails", "java-row", BUNDLE_JDK,
             "temurin-jdk-mac-x64\"", "temurin-jdk-mac-x86\"", "temurin-jdk-mac-x86"),
        case("Java rows with different versions fail", "java-version", MANIFEST,
             f"{java['url']} {java['version']}", f"{java['url']} 0.0+0",
             "ROWS=", BUNDLE_JDK),
        case("a row setup-emscripten.sh fetches missing from the manifest fails", "emscripten-row",
             SETUP_EMSCRIPTEN, "emscripten-node-mac-arm64 ", "emscripten-node-mac-x64 ", "emscripten-node-mac-x64"),
        case("a record row setup-emscripten.sh fetches fails", "emscripten-record", MANIFEST,
             "emscripten-python-mac-arm64 file sha256", "emscripten-python-mac-arm64 record sha256",
             "ROWS=", SETUP_EMSCRIPTEN),
        case("a uses: by tag fails", "uses", f"{WORKFLOWS}/build.yml",
             "\n      - uses: actions/checkout@", "\n      - uses: actions/checkout@v4\n      - uses: x/y@",
             "actions/checkout@v4"),
        case("a sample code checkout with no ref: fails", "no-ref", f"{WORKFLOWS}/build.yml",
             f"{samples}\n          ref: ", f"{samples}\n          # ref: ", samples),
        case("a sample code checkout at a branch fails", "branch-ref", f"{WORKFLOWS}/build.yml",
             f"{samples}\n          ref: ", f"{samples}\n          ref: refs/heads/", samples),
        case("a curl download in a run step fails", "curl", f"{WORKFLOWS}/build.yml",
             "\n      - run: ./tools/GHAction/daily_env.sh",
             "\n      - run: curl -fsSLo jre.tgz https://example.com/jre.tgz"
             "\n      - run: ./tools/GHAction/daily_env.sh",
             "curl -fsSLo"),
        case("a wget download in a run step fails", "wget", f"{WORKFLOWS}/build.yml",
             "\n      - run: ./tools/GHAction/daily_env.sh",
             "\n      - run: wget https://example.com/jre.tgz\n      - run: ./tools/GHAction/daily_env.sh",
             "wget https"),
        case("a download on a chat post's line fails", "chat-download", f"{WORKFLOWS}/build.yml",
             "\n      - run: ./tools/GHAction/daily_env.sh",
             "\n      - run: curl -sL -o jre.tgz https://example.com/jre.tgz"
             " -X POST https://slack.com/api/chat.postMessage"
             "\n      - run: ./tools/GHAction/daily_env.sh",
             "curl -sL -o jre.tgz"),
        case("a chat post that writes a file fails", "chat-output", f"{WORKFLOWS}/build.yml",
             "\n      - run: ./tools/GHAction/daily_env.sh",
             "\n      - run: curl -X POST https://slack.com/api/chat.postMessage --output reply.json"
             "\n      - run: ./tools/GHAction/daily_env.sh",
             "--output reply.json"),
        case("a chat post followed by a second fetch fails", "chat-second", f"{WORKFLOWS}/build.yml",
             "\n      - run: ./tools/GHAction/daily_env.sh",
             "\n      - run: curl -X POST https://slack.com/api/chat.postMessage; wget https://example.com/jre.tgz"
             "\n      - run: ./tools/GHAction/daily_env.sh",
             "; wget https"),
        case("jcenter() back in a Gradle file fails", "jcenter", f"{ANDROID}/settings.gradle.kts",
             "mavenCentral()", "jcenter()", "jcenter()"),
        case("a template include that matches the verification file fails", "include", APP_GRADLE,
             "\"gradle/wrapper/**\")", "\"gradle/**\")", "\"gradle/**\")"),
        case("a template from(rootDir) with no include fails", "no-include", APP_GRADLE,
             "    from(android.sdkDirectory) {",
             "    from(\"$rootDir\") {\n        into(\"extra\")\n    }\n    from(android.sdkDirectory) {",
             "from(\"$rootDir\")"),
        ("a missing dependency verification file fails", run_check(no_verification), 1,
         f"{VERIFICATION_FILE}: missing"),
        ("an unreadable workflow cannot be checked", unreadable_run, 2, "cannot read .github/workflows/build.yml"),
        ("a missing manifest cannot be checked", run_check(no_manifest), 2, f"cannot read {MANIFEST}"),
    ]


def run_cases(source, base, tree=""):
    """Run every case on source's inputs, print each, and return how many failed."""
    failures = 0
    for title, (code, output), want_code, want_text in selftest_cases(source, base):
        ok = code == want_code and want_text in output
        failures += not ok
        print(f"{'ok  ' if ok else 'FAIL'} {tree}{title} (exit {code})")
        if not ok:
            print(f"     wanted exit {want_code} and {want_text!r}; output:\n{output}")
    return failures


def bumped_inputs(source, base):
    """A copy of the inputs with another version of the plugin, Gradle and Java in every file that names one."""
    rows = load_manifest(source)
    root = copy_inputs(source, base, "bumped")
    for name, new, paths in (("android-gradle-plugin", "97.1.0", (MANIFEST, ROOT_GRADLE)),
                             ("gradle-distribution", "98.2", (MANIFEST, WRAPPER_PROPERTIES)),
                             ("temurin-jdk-mac-x64", "99.0.3", (MANIFEST,))):
        old = rows[name]["version"].split("+")[0]
        for path in paths:
            full = os.path.join(root, path)
            with open(full, encoding="utf-8") as f:
                text = f.read()
            with open(full, "w", encoding="utf-8") as f:
                f.write(text.replace(old, new))
    return root


def selftest():
    base = tempfile.mkdtemp(prefix="toolchain-check-")
    try:
        failures = run_cases(DEFAULT_ROOT, base)
        try:
            failures += run_cases(bumped_inputs(DEFAULT_ROOT, base), os.path.join(base, "after-bump"), "after a bump: ")
        except CheckError as e:
            failures += 1
            print(f"FAIL after a bump: {e}")
        print(f"toolchain-check selftest: {failures} failed")
        return 1 if failures else 0
    finally:
        shutil.rmtree(base)


# ---------------------------------------------------------------- main

def main(argv):
    parser = argparse.ArgumentParser(prog="toolchain-check", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)
    check_mode = modes.add_parser("check")
    check_mode.add_argument("--root", default=DEFAULT_ROOT)
    modes.add_parser("selftest")
    args = parser.parse_args(argv)
    if args.mode == "selftest":
        return selftest()
    return check(args.root)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except CheckError as e:
        print(f"toolchain-check: cannot check: {e}", file=sys.stderr)
        sys.exit(2)
    except Exception as e:
        print(f"toolchain-check: cannot check: unexpected {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(2)
