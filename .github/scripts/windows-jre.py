#!/usr/bin/env python3
"""Lays an Eclipse Temurin JDK for Windows out as the jre folder the Simulator and CoronaBuilder look for.

usage: windows-jre.py lay SOURCE DEST [--other-temurin-21]
       windows-jre.py selftest

lay       SOURCE is Adoptium's zip or an unpacked JDK folder. The zip's top folder, jmods and lib/src.zip are
          left out; legal, NOTICE, release and bin/server/*.jsa stay. It refuses a release file of another
          version or maker, a JDK without a file the engine calls, a path or link that leaves the folder, and
          a DEST that exists. Nothing is downloaded. Prints files and bytes before and after.
          --other-temurin-21   accept another Temurin 21 than VERSION, and say so.
selftest  lays small planted JDKs out and checks each refusal.
Exit status 1 when refused, 2 when the source cannot be read or DEST cannot be written.
"""
import argparse, contextlib, io, os, re, shutil, stat, sys, tempfile, time, warnings, zipfile
from pathlib import Path

VERSION = "21.0.13.1+2"
MAKER = "Eclipse Adoptium"
NEEDED = ["bin/jarsigner.exe", "bin/keytool.exe", "bin/java.exe", "bin/javac.exe", "release"]
LEFT_OUT = ("jmods/", "lib/src.zip")

class Refused(Exception): pass

def safe_parts(name):
    """a path inside the folder, split, or Refused"""
    parts = name.replace("\\", "/").split("/")
    if parts[0] == "" or re.match(r"^[A-Za-z]:", parts[0]) or ".." in parts:
        raise Refused("a path leaves the folder: " + name)
    return [p for p in parts if p not in ("", ".")]

def zip_entries(path):
    """Adoptium's zip -> {path below its one top folder: (bytes, reader)}"""
    z = zipfile.ZipFile(path); entries = {}; tops = set()
    for info in z.infolist():
        parts = safe_parts(info.filename)
        if stat.S_ISLNK(info.external_attr >> 16): raise Refused("a link in the zip: " + info.filename)
        if info.is_dir() or not parts: continue
        tops.add(parts[0]); rel = "/".join(parts[1:])
        if len(tops) > 1: raise Refused("more than one top folder in the zip: " + ", ".join(sorted(tops)))
        if len(parts) < 2 or rel in entries: raise Refused("not one JDK under one top folder: " + info.filename)
        entries[rel] = (info.file_size, lambda info=info: z.open(info))
    return entries

def folder_entries(path):
    """an unpacked JDK folder, the one that holds release -> {path: (bytes, reader)}"""
    root = Path(path).resolve(); entries = {}
    for folder, dirs, files in os.walk(root):
        for name in dirs + files:
            p = Path(folder, name)
            if p.is_symlink(): raise Refused("a link in the folder: " + str(p.relative_to(root)))
            if name in files: entries[p.relative_to(root).as_posix()] = (p.stat().st_size, lambda p=p: open(p, "rb"))
    return entries

def release_values(entries):
    with entries["release"][1]() as f: text = f.read().decode("utf-8-sig", "replace")
    return dict((m.group(1), m.group(2)) for m in re.finditer(r'^(\w+)="?(.*?)"?\s*$', text, re.M))

def check_release(entries, other):
    """-> the version, or Refused when the release file names another maker or version"""
    values = release_values(entries)
    maker, version = values.get("IMPLEMENTOR", "?"), re.sub(r"-LTS$", "", values.get("JAVA_RUNTIME_VERSION", "?"))
    if maker != MAKER: raise Refused("the release file names %s %s, not %s %s" % (maker, version, MAKER, VERSION))
    if version == VERSION: return version
    if not other: raise Refused("the release file names Temurin %s, not %s (--other-temurin-21 accepts it)" % (version, VERSION))
    if re.split(r"[.+-]", version)[0] != "21": raise Refused("the release file names Temurin %s, not a Temurin 21" % version)
    print("windows-jre: --other-temurin-21: Temurin %s laid out in place of %s" % (version, VERSION))
    return version

def check_needed(entries):
    missing = [n for n in NEEDED if n not in entries]
    if not any(rel.startswith("legal/") for rel in entries): missing.append("legal")
    if missing: raise Refused("the JDK has no " + ", ".join(missing))

def count(entries): return "%d files, %d bytes" % (len(entries), sum(size for size, _ in entries.values()))

def write(entries, folder):
    for rel, (_, reader) in entries.items():
        target = folder / rel; target.parent.mkdir(parents=True, exist_ok=True)
        with reader() as src, open(target, "wb") as out: shutil.copyfileobj(src, out)

def rename(partial, dest):
    """On Windows a virus scanner may still hold a file of a folder that was just written: ten tries, a second apart."""
    for left in range(9, -1, -1):
        try: return os.rename(partial, dest)
        except PermissionError:
            if not left: raise
            time.sleep(1)

def lay(source, dest, other=False):
    source, dest = Path(source), Path(dest)
    if os.path.lexists(dest): raise Refused("%s exists; a jre is never laid over another" % dest)
    entries = folder_entries(source) if source.is_dir() else zip_entries(source)
    print("windows-jre: %s: %s" % (source, count(entries)))
    check_needed(entries)
    version = check_release(entries, other)
    kept = {rel: e for rel, e in entries.items() if not rel.startswith(LEFT_OUT)}
    # Not mkdtemp, which closes the folder to everyone but its maker.
    partial = dest.parent / ("%s.partial.%d" % (dest.name, os.getpid()))
    partial.mkdir(parents=True)
    try:
        write(kept, partial); rename(partial, dest)
    except BaseException:
        shutil.rmtree(partial, ignore_errors=True); raise
    written = {p.relative_to(dest).as_posix(): (p.stat().st_size, None) for p in dest.rglob("*") if p.is_file()}
    print("windows-jre: %s: Temurin %s, %s; %d left out (jmods, lib/src.zip)" % (dest, version, count(written), len(entries) - len(kept)))
    return written

PLANTED_KEPT = ["bin/jarsigner.exe", "bin/keytool.exe", "bin/java.exe", "bin/javac.exe", "release", "bin/server/jvm.dll",
        "bin/server/classes.jsa", "legal/java.base/LICENSE", "NOTICE", "lib/modules"]

def planted_jdk(folder, release=None, drop=()):
    """a small JDK home as Temurin's Windows build lays it out"""
    files = {n: "x" for n in PLANTED_KEPT + ["lib/src.zip", "jmods/java.base.jmod"]}
    files["release"] = release or 'IMPLEMENTOR="%s"\nJAVA_RUNTIME_VERSION="%s-LTS"\n' % (MAKER, VERSION)
    for rel, text in files.items():
        if rel in drop or any(rel.startswith(d + "/") for d in drop): continue
        (folder / rel).parent.mkdir(parents=True, exist_ok=True); (folder / rel).write_text(text)
    return folder

def planted_zip(path, home, top="jdk-" + VERSION, extra=()):
    with zipfile.ZipFile(path, "w") as z:
        for p in sorted(home.rglob("*")):
            if p.is_file(): z.write(p, top + "/" + p.relative_to(home).as_posix())
        for name, data in extra: z.writestr(name, data)
    return path

def refused(source, dest, other=False):
    """-> the refusal's text; DEST must still not exist"""
    try:
        with contextlib.redirect_stdout(io.StringIO()): lay(source, dest, other)
    except Refused as e:
        assert not os.path.lexists(dest) or os.listdir(dest) == ["old"], dest
        assert not list(dest.parent.glob("*.partial.*")), "a partial folder was left"
        return str(e)
    raise AssertionError("not refused: %s" % source)

def selftest(a):
    with tempfile.TemporaryDirectory() as t:
        t = Path(t); good = planted_jdk(t / "good")
        want = set(PLANTED_KEPT)
        for name, source in (("zip", planted_zip(t / "good.zip", good)), ("folder", good)):
            with contextlib.redirect_stdout(io.StringIO()) as out: got = lay(source, t / ("jre-" + name))
            assert set(got) == want, (name, sorted(set(got) ^ want))
            assert "12 files" in out.getvalue() and "10 files" in out.getvalue() and "2 left out" in out.getvalue(), out.getvalue()

        with contextlib.redirect_stdout(io.StringIO()): assert set(lay(good, t / "no" / "Bin" / "jre")) == want
        real, tries = (os.rename, time.sleep), []
        def held(a, b):
            tries.append(b)
            if len(tries) < 3: raise PermissionError("held")
            real[0](a, b)
        try:
            os.rename, time.sleep = held, lambda s: None
            with contextlib.redirect_stdout(io.StringIO()): assert set(lay(good, t / "held")) == want and len(tries) == 3
        finally: os.rename, time.sleep = real

        (t / "mixed").mkdir(); (t / "mixed" / "old").write_text("x")
        assert "never laid over" in refused(good, t / "mixed")
        two = planted_zip(t / "two.zip", good, extra=[("jdk-17.0.6/bin/java.exe", "x")])
        assert "more than one top folder" in refused(two, t / "jre")
        with warnings.catch_warnings():
            warnings.simplefilter("ignore"); twice = planted_zip(t / "twice.zip", good, extra=[("jdk-%s/bin/java.exe" % VERSION, "y")])
        assert "not one JDK" in refused(twice, t / "jre")
        for i, name in enumerate(["jdk-%s/../../evil.txt" % VERSION, "/evil.txt", "C:/evil.txt", "jdk-%s\\..\\..\\evil.txt" % VERSION]):
            assert "leaves the folder" in refused(planted_zip(t / ("leave%d.zip" % i), good, extra=[(name, "x")]), t / "jre")
        assert not (t / "evil.txt").exists() and not Path("/evil.txt").exists()
        link = zipfile.ZipInfo("jdk-%s/legal/link" % VERSION); link.external_attr = (stat.S_IFLNK | 0o777) << 16
        assert "a link in the zip" in refused(planted_zip(t / "link.zip", good, extra=[(link, "../../..")]), t / "jre")
        linked = planted_jdk(t / "linked"); (linked / "legal" / "up").symlink_to("../..")
        assert "a link in the folder" in refused(linked, t / "jre")

        for rule in ["bin/jarsigner.exe", "bin/keytool.exe", "bin/java.exe", "bin/javac.exe", "legal"]:
            assert refused(planted_jdk(t / ("no-" + rule.replace("/", "-")), drop=[rule]), t / "jre").endswith("has no " + rule), rule
        assert "has no release" in refused(planted_jdk(t / "no-release", drop=["release"]), t / "jre")

        other = planted_jdk(t / "other", 'IMPLEMENTOR="%s"\nJAVA_RUNTIME_VERSION="21.0.14+7-LTS"\n' % MAKER)
        assert "accepts it" in refused(other, t / "jre")
        with contextlib.redirect_stdout(io.StringIO()) as out: lay(other, t / "jre-other", True)
        assert "--other-temurin-21: Temurin 21.0.14+7 laid out in place of " + VERSION in out.getvalue(), out.getvalue()
        old = planted_jdk(t / "old", 'IMPLEMENTOR="%s"\nJAVA_RUNTIME_VERSION="17.0.6+10"\n' % MAKER)
        assert "not a Temurin 21" in refused(old, t / "jre", True)
        maker = planted_jdk(t / "maker", 'IMPLEMENTOR="JetBrains s.r.o."\nJAVA_RUNTIME_VERSION="%s"\n' % VERSION)
        assert "names JetBrains" in refused(maker, t / "jre", True)
    print("selftest passed"); return 0

def lay_command(a):
    lay(a.source, a.dest, a.other_temurin_21); return 0

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    l = sub.add_parser("lay"); l.add_argument("source"); l.add_argument("dest"); l.add_argument("--other-temurin-21", action="store_true")
    l.set_defaults(run=lay_command)
    sub.add_parser("selftest").set_defaults(run=selftest)
    if hasattr(sys.stdout, "reconfigure"): sys.stdout.reconfigure(encoding="utf-8", errors="replace", line_buffering=True)
    args = ap.parse_args()
    try:
        return args.run(args)
    except Refused as e:
        print("windows-jre: refused: %s" % e, file=sys.stderr); return 1
    except (OSError, zipfile.BadZipFile) as e:
        print("windows-jre: cannot lay out: %s" % e, file=sys.stderr); return 2

if __name__ == "__main__":
    sys.exit(main())
