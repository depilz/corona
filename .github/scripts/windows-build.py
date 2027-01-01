#!/usr/bin/env python3
"""Builds the Windows solutions with MSBuild and reports every error in one place.

usage: windows-build.py build SOLUTION [--config Release] [--out FOLDER]
       windows-build.py report [--out FOLDER]
       windows-build.py selftest

build   compiles one solution. When a project fails, the projects that never started because
        of it are compiled on their own (no link), so one run shows the errors of all of them.
report  prints the first errors as annotations, writes the job summary, checks that the
        programs exist, and ends with status 1 when anything failed.
"""
import argparse, json, os, re, subprocess, sys, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WIN = ROOT / "platform" / "windows"
OUTPUTS = {
    "Corona.Shell.sln": ["Bin/Lua/lua.exe", "Bin/Lua/luac.exe", "Bin/Lua/lua.dll", "Bin/Corona/lua.dll",
        "Bin/Corona/pthreads.dll", "Bin/Corona/OpenAL32.dll", "Bin/Corona/ALmixer.dll",
        "Bin/Corona/CoronaLabs.Corona.Native.dll", "Bin/Corona/Corona.Shell.exe",
        "Bin/Corona/Resources/AppTemplates/Win32/Template.zip", "Bin/Corona/msvcp140.dll", "Bin/Corona/vcruntime140.dll"],
    "Corona.Simulator.sln": ["Bin/Corona/Corona Simulator.exe", "Bin/Corona/Corona.Console.exe",
        "Bin/Corona/Corona.Debugger.exe", "Bin/Corona/Corona.LiveServer.exe",
        "Bin/Corona/Resources/CoronaLabs.Corona.Native.dll", "Bin/Corona/Resources/homescreen/main.lua",
        "Bin/Corona/Corona3rdPartyLicenses.txt", "Bin/Corona/mfc140u.dll"],
    "CoronaBuilder.sln": ["Bin/Corona/CoronaBuilder.exe", "Bin/Corona/lfs.dll"],
}
WITH_PLACE = re.compile(r"^\s*(?:\d+>)?(?P<file>[^\s(][^(]*?)\((?P<line>\d+)(?:,\d+)*\)\s*:\s*(?:fatal )?error (?P<code>\w+)\s*:\s*(?P<text>.*?)(?:\s+\[(?P<proj>[^\[\]]+)\])?\s*$")
NO_PLACE = re.compile(r"^\s*(?:\d+>)?(?P<file>[^:]*(?::\\[^:]*)?)\s*:\s*(?:[\w ]*?)(?:fatal )?error (?P<code>\w+)\s*:\s*(?P<text>.*?)(?:\s+\[(?P<proj>[^\[\]]+)\])?\s*$")
DONE = re.compile(r"^\s*(?:\d+>)?(\S.*?\.vcxproj) -> ")

def parse(lines):
    """MSBuild error lines -> unique errors, each with how often it was seen."""
    seen = {}
    for line in lines:
        m = WITH_PLACE.match(line) or NO_PLACE.match(line)
        if not m: continue
        d = m.groupdict()
        proj = (d.get("proj") or "").split("::")[0].replace("\\", "/").rsplit("/", 1)[-1]
        key = (d["file"].strip(), d.get("line"), d["code"], d["text"])
        e = seen.setdefault(key, {"file": key[0], "line": key[1], "code": key[2], "text": key[3], "projects": [], "count": 0})
        e["count"] += 1
        if proj and proj not in e["projects"]: e["projects"].append(proj)
    return list(seen.values())

def in_repo(path):
    """a path as the repository spells it, or None"""
    p = os.path.normpath(path.replace("\\", "/")).replace("\\", "/")
    root = str(ROOT).replace("\\", "/")
    return p[len(root) + 1:] if p.lower().startswith(root.lower() + "/") else None

def escape(s, prop=False):
    s = s.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    return s.replace(":", "%3A").replace(",", "%2C") if prop else s

def projects(sln, config):
    text = (WIN / sln).read_text(encoding="utf-8-sig", errors="replace")
    out = []
    for m in re.finditer(r'^Project\("[^"]+"\) = "[^"]+", "([^"]+\.vcxproj)", "(\{[^}]+\})"', text, re.M):
        c = re.search(re.escape(m.group(2)) + r"\." + re.escape(config) + r"\|Win32\.Build\.0 = ([^|\s]+)\|", text, re.I)
        if c: out.append((m.group(1).replace("\\", "/"), c.group(1)))
    return out

def toolsets(project):
    """the toolsets a project's configurations name"""
    return set(re.findall(r"<PlatformToolset>([^<]*)<", project.read_text(encoding="utf-8-sig", errors="replace")))

def msbuild_path():
    vswhere = Path(os.environ["ProgramFiles(x86)"]) / "Microsoft Visual Studio/Installer/vswhere.exe"
    found = subprocess.run([str(vswhere), "-latest", "-version", "[17.0,18.0)", "-products", "*", "-requires",
        "Microsoft.Component.MSBuild", "-find", r"MSBuild\Current\Bin\MSBuild.exe"], capture_output=True, text=True, check=True).stdout.split("\n")
    if not found[0].strip(): sys.exit("MSBuild of Visual Studio 2022 was not found")
    return found[0].strip()

def run(cmd, log):
    print(subprocess.list2cmdline(cmd), flush=True)
    with open(log, "a", encoding="utf-8") as f:
        p = subprocess.Popen(cmd, cwd=WIN, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                             text=True, encoding="utf-8", errors="replace")
        for line in p.stdout:
            print(line, end="", flush=True); f.write(line)
        return p.wait()

def build(a):
    out = Path(a.out).resolve(); out.mkdir(parents=True, exist_ok=True)
    name = Path(a.solution).stem; log = out / (name + ".log")
    # The Simulator's post-build calls "$(DevEnvDir)devenv Corona.Shell.sln"; an empty folder makes that line fail and go on.
    common = ["-p:Platform=Win32", "-p:DevEnvDir=" + str(out / "no-devenv") + "\\", "-nodeReuse:false", "-nologo", "-verbosity:minimal"]
    ms = msbuild_path(); start = time.time()
    code = run([ms, a.solution, "-m", "-p:Configuration=" + a.config, *common, "-consoleLoggerParameters:Summary;ForceNoAlign",
        "-binaryLogger:" + str(out / (name + ".binlog")),
        "-fileLogger1", "-fileLogger2",
        "-fileLoggerParameters1:ErrorsOnly;Encoding=UTF-8;LogFile=" + str(out / (name + ".errors.txt")),
        "-fileLoggerParameters2:WarningsOnly;Encoding=UTF-8;LogFile=" + str(out / (name + ".warnings.txt"))], log)
    lines = log.read_text(encoding="utf-8").splitlines()
    errors = parse(lines); swept = []
    if code:
        done = {m.group(1).replace("\\", "/").rsplit("/", 1)[-1].lower() for m in map(DONE.match, lines) if m}
        failed = {p.lower() for e in errors for p in e["projects"]}
        for rel, cfg in projects(a.solution, a.config):
            base = rel.rsplit("/", 1)[-1]
            if base.lower() in done | failed: continue
            swept.append(base); one = out / ("compile-only." + base + ".log")
            print("::group::compile only: " + base, flush=True)
            run([ms, rel, "-t:ClCompile", "-p:Configuration=" + cfg, "-p:SolutionDir=" + str(WIN) + "\\",
                 "-p:BuildProjectReferences=false", *common], one)
            print("::endgroup::", flush=True)
            errors += [e for e in parse(one.read_text(encoding="utf-8").splitlines()) if e not in errors]
    missing = [f for f in OUTPUTS.get(a.solution, []) if not (WIN / f).is_file() or (WIN / f).stat().st_size == 0]
    (out / (name + ".json")).write_text(json.dumps({"solution": a.solution, "exit": code, "seconds": round(time.time() - start),
        "projects": len(projects(a.solution, a.config)), "errors": errors, "compiled_alone": swept, "missing": missing}, indent=1), encoding="utf-8")
    print("%s: exit %d, %d different errors, %d outputs missing" % (a.solution, code, len(errors), len(missing)))
    return 1 if code or missing else 0

def annotation(e):
    path = in_repo(e["file"]); where = ""
    if path: where = "file=%s%s," % (escape(path, True), ",line=" + e["line"] if e["line"] else "")
    who = ", ".join(e["projects"][:3]) or "MSBuild"
    text = e["text"] if path else e["file"] + ": " + e["text"]
    return "::error %stitle=%s::%s" % (where, escape("%s in %s" % (e["code"], who), True), escape(text))

def report(a):
    out = Path(a.out); rows = ["| Solution | Result | Errors | Missing outputs | Time |", "|---|---|---|---|---|"]; detail = []; bad = 0; notes = []
    for sln in OUTPUTS:
        f = out / (Path(sln).stem + ".json")
        if not f.is_file():
            rows.append("| %s | not run | | | |" % sln); bad = 1; continue
        r = json.loads(f.read_text(encoding="utf-8")); ok = not r["exit"] and not r["missing"]; bad |= not ok
        rows.append("| %s | %s | %d | %s | %d s |" % (sln, "built" if ok else "FAILED", len(r["errors"]), ", ".join(r["missing"]) or "none", r["seconds"]))
        notes += [annotation(e) for e in r["errors"]]
        notes += ["::error title=Missing output::%s was not produced by %s" % (escape(m), sln) for m in r["missing"]]
        if r["errors"]:
            detail += ["", "### " + sln, ""]
            detail += ["- `%s%s` **%s** %s (%s, %d times)" % (in_repo(e["file"]) or e["file"], ":" + e["line"] if e["line"] else "", e["code"],
                       e["text"].replace("|", "\\|")[:400], ", ".join(e["projects"]) or "-", e["count"]) for e in r["errors"][:150]]
            if r["compiled_alone"]: detail += ["", "Compiled alone, because a project they need failed: " + ", ".join(r["compiled_alone"])]
    print("\n".join(notes[:10]))          # GitHub keeps 10 error annotations of one step
    if len(notes) > 10: print("%d more in the summary and in the logs artifact" % (len(notes) - 10))
    text = "\n".join(["## Windows build", ""] + rows + detail) + "\n"
    print(text)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f: f.write(text[:900000])
    return 1 if bad else 0

def selftest(a):
    root = str(ROOT).replace("/", "\\")
    got = parse([
        root + r"\librtt\Rtt_Lua.cpp(12,5): error C2065: 'x': undeclared identifier [" + root + r"\platform\windows\Corona.Rtt.Library\Corona.Rtt.Library.Win32.vcxproj]",
        root + r"\librtt\Rtt_Lua.cpp(12,5): error C2065: 'x': undeclared identifier [" + root + r"\platform\windows\Corona.Rtt.Library\Corona.Rtt.Library.Win32.vcxproj]",
        r"Rtt_Sock.obj : error LNK2019: unresolved external symbol _a [C:\w\Corona.Shell.vcxproj]",
        r"LINK : fatal error LNK1104: cannot open file 'mfc140u.lib' [C:\w\Corona.Simulator.vcxproj]",
        r'C:\VS\Microsoft.CppCommon.targets(159,5): error MSB3073: The command "call x" exited with code 1. [C:\w\Lua.Compiler.vcxproj]',
        r"c:\a b\x.h(3): fatal error C1083: Cannot open include file: 'afxwin.h': No such file or directory [C:\w\Corona.Simulator.vcxproj]",
        r"MSBUILD : error MSB1009: Project file does not exist.",
        r"C:\w\a.cpp(4,2): warning C4996: 'error C1': old [C:\w\a.vcxproj]", "    0 Error(s)", "Build FAILED."])
    want = ["C2065", "LNK2019", "LNK1104", "MSB3073", "C1083", "MSB1009"]
    assert [e["code"] for e in got] == want, [e["code"] for e in got]
    assert got[0]["count"] == 2 and got[0]["projects"] == ["Corona.Rtt.Library.Win32.vcxproj"], got[0]
    assert got[2]["file"] == "LINK" and got[4]["line"] == "3", got
    assert escape("a%b\nc:d", True) == "a%25b%0Ac%3Ad"
    assert DONE.match(r"  Lua.Library.Win32.vcxproj -> C:\w\lua.dll").group(1) == "Lua.Library.Win32.vcxproj"
    assert annotation(got[0]).startswith("::error file=librtt/Rtt_Lua.cpp,line=12,title=C2065 in Corona.Rtt"), annotation(got[0])
    for s in OUTPUTS: assert projects(s, "Release"), s
    # A project left on an older toolset still links with the others, so nothing else would show it.
    named = {rel: toolsets(WIN / rel) for s in OUTPUTS for rel, _ in projects(s, "Release")}
    assert all(t == {"v143"} for t in named.values()), {rel: sorted(t) for rel, t in named.items() if t != {"v143"}}
    print("selftest passed:", {s: len(projects(s, "Release")) for s in OUTPUTS}); return 0

if __name__ == "__main__":
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build"); b.add_argument("solution"); b.add_argument("--config", default="Release"); b.set_defaults(run=build)
    r = sub.add_parser("report"); r.set_defaults(run=report); t = sub.add_parser("selftest"); t.set_defaults(run=selftest)
    for p in (b, r): p.add_argument("--out", default="windows-logs")
    if hasattr(sys.stdout, "reconfigure"): sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    args = ap.parse_args(); sys.exit(args.run(args))
