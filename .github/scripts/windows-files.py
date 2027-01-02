#!/usr/bin/env python3
"""Checks, without Windows, that every file the live Windows projects name exists.

usage: windows-files.py REPO [--config Release] [--includes] [--solution NAME.sln ...]

Reads the solutions, follows each project and its imports the way MSBuild does (properties,
then item definitions, then items, with the conditions these projects use), resolves the
macros and looks every path up without regard to case. Symbolic links are never followed:
a path that needs one is reported, because a Windows checkout may write it as a text file.
Exit status 1 when a file the build needs is missing.
"""
import argparse, glob, os, re, sys
import xml.etree.ElementTree as ET

SOLUTIONS = ["Corona.Shell.sln", "Corona.Simulator.sln", "CoronaBuilder.sln"]
NEEDED = {"ClCompile", "ResourceCompile", "CustomBuild", "LuaToCpp", "ProjectReference", "Midl", "Manifest"}
LISTED = {"ClInclude", "None", "Image", "Text", "Font", "Xml", "Natvis"}

class Tree:
    """Case-insensitive lookups under one folder, never through a symbolic link."""
    def __init__(self, root):
        self.root, self.cache = os.path.realpath(root), {}
    def _list(self, d):
        if d not in self.cache:
            try: self.cache[d] = {n.lower(): n for n in os.listdir(d)}
            except OSError: self.cache[d] = {}
        return self.cache[d]
    def find(self, path):
        """-> (real path or None, passed a link?)"""
        path = os.path.normpath(path)
        rel = os.path.relpath(path, self.root)
        if rel == ".": return self.root, False
        if rel.startswith(".."): return None, False
        cur, link = self.root, False
        for part in rel.split(os.sep):
            name = self._list(cur).get(part.lower())
            if name is None: return None, link
            cur = os.path.join(cur, name)
            link = link or os.path.islink(cur)
        return cur, link
    def rel(self, p): return os.path.relpath(p, self.root)

def local(e): return e.tag.split("}")[-1]

class Project:
    def __init__(self, tree, path, solution_dir, config, platform):
        self.tree, self.path = tree, path
        self.props = {}
        self.dir = os.path.dirname(path)
        self.set("SolutionDir", solution_dir + "/"); self.set("ProjectDir", self.dir + "/")
        self.set("Configuration", config); self.set("Platform", platform)
        self.set("ConfigurationName", config); self.set("PlatformName", platform); self.set("PlatformTarget", "x86")
        name = os.path.splitext(os.path.basename(path))[0]
        self.set("ProjectName", name); self.set("MSBuildProjectName", name)
        self.fixed = {"configuration", "platform", "solutiondir"}
        self.imports, self.items, self.defs, self.unknown = [], [], {}, set()
        self.bodies = []            # (element, file) of everything imported, in order
        self._properties(path)
        for g, f in self.bodies: self._definitions(g, f)
        for g, f in self.bodies: self._items(g, f)

    def set(self, k, v): self.props[k.lower()] = v
    def expand(self, s, meta=None):
        s = s or ""
        def one(m):
            k = m.group(1).lower()
            if k not in self.props: self.unknown.add(m.group(1))
            return self.props.get(k, "")
        for _ in range(8):
            t = re.sub(r"\$\(([A-Za-z0-9_.]+)\)", one, s)
            if t == s: break
            s = t
        return s
    def cond(self, e, meta=None):
        c = e.get("Condition")
        if not c: return True
        c = re.sub(r"%\((?:\w+\.)?(\w+)\)", lambda m: (meta or {}).get(m.group(1), ""), self.expand(c))
        ex = re.compile(r"(!?)\s*exists\(\s*'([^']*)'\s*\)", re.I)
        def exists(m):
            p = m.group(2).replace("\\", "/")
            r = bool(p) and self.tree.find(os.path.join(self.dir, p))[0] is not None
            return str(r != bool(m.group(1)))
        c = ex.sub(exists, c)
        def cmp(m):
            a, op, b = m.group(1).lower(), m.group(2), m.group(3).lower()
            return str((a == b) == (op == "=="))
        c = re.sub(r"'([^']*)'\s*(==|!=)\s*'([^']*)'", cmp, c)
        c = re.sub(r"\bor\b", " or ", re.sub(r"\band\b", " and ", c, flags=re.I), flags=re.I)
        if not re.fullmatch(r"[\s()]*(?:(?:True|False|and|or)[\s()]*)+", c):
            raise SystemExit("condition not understood in %s: %s" % (self.path, e.get("Condition")))
        return eval(c, {"__builtins__": {}})     # only True/False/and/or/() can reach here

    def _properties(self, f):
        root = ET.parse(f).getroot()
        def imp(e):
            if not self.cond(e): return
            raw = e.get("Project")
            if re.search(r"\$\((VCTargetsPath|UserRootDir)", raw): return
            p = os.path.join(os.path.dirname(f), self.expand(raw).replace("\\", "/"))
            real, link = self.tree.find(p)
            self.imports.append((raw, f, real, link))
            if real: self._properties(real)
        for e in root:
            t = local(e)
            if t == "Import": imp(e)
            elif t == "ImportGroup" and self.cond(e):
                for c in e: imp(c)
            elif t == "PropertyGroup" and self.cond(e):
                for c in e:
                    if self.cond(c) and local(c).lower() not in self.fixed: self.set(local(c), self.expand(c.text))
            elif t in ("ItemDefinitionGroup", "ItemGroup"): self.bodies.append((e, f))
    def _definitions(self, g, f):
        if local(g) != "ItemDefinitionGroup" or not self.cond(g): return
        for it in g:
            d = self.defs.setdefault(local(it), {})
            for m in it:
                if self.cond(m):
                    v = self.expand(m.text)
                    d[local(m)] = re.sub(r"%\((\w+)\)", lambda x: d.get(x.group(1), ""), v)
    def _items(self, g, f):
        if local(g) != "ItemGroup" or not self.cond(g): return
        for it in g:
            inc = it.get("Include")
            if inc is None or not self.cond(it): continue
            meta = dict(self.defs.get(local(it), {}))
            for m in it:
                if self.cond(m, meta):
                    v = self.expand(m.text)
                    meta[local(m)] = re.sub(r"%\((\w+)\)", lambda x: meta.get(x.group(1), ""), v)
            for one in self.expand(inc).split(";"):
                if one.strip(): self.items.append((local(it), one.strip(), meta, f))
    def abs(self, p): return os.path.normpath(os.path.join(self.dir, p.strip().strip('"').replace("\\", "/")))

def solution(path, want):
    text = open(path, encoding="utf-8-sig", errors="replace").read()
    names = {}
    for m in re.finditer(r'^Project\("[^"]+"\) = "([^"]+)", "([^"]+\.vcxproj)", "(\{[^}]+\})"', text, re.M):
        names[m.group(3).upper()] = m.group(2).replace("\\", "/")
    out = []
    for guid, rel in names.items():
        m = re.search(re.escape(guid) + r"\." + re.escape(want) + r"\|Win32\.Build\.0 = ([^|\s]+)\|(\S+)", text, re.I)
        if m: out.append((rel, m.group(1), m.group(2)))
        else: print("note: %s does not build %s in %s" % (os.path.basename(path), rel, want))
    return out

RC = re.compile(rb'^[ \t]*[\w.]+[ \t]+(ICON|BITMAP|CURSOR|FONT|HTML|RCDATA|RT_\w+|PNG|JPG|24|\d+)[ \t]+(?:(?:MOVEABLE|PURE|DISCARDABLE|LOADONCALL)[ \t]+)*"([^"]+)"', re.M)
INC = re.compile(rb'^[ \t]*#[ \t]*(?:include|import)[ \t]*([<"])([^>"]+)[>"]', re.M)
def scan(tree, start, dirs, seen, unresolved):
    todo = [start]
    while todo:
        f = todo.pop()
        if f in seen: continue
        seen.add(f)
        try: data = open(f, "rb").read()
        except OSError: continue
        for q, name in INC.findall(data):
            name = name.decode("latin1").replace("\\", "/")
            for d in ([os.path.dirname(f)] if q == b'"' else []) + dirs:
                real, link = tree.find(os.path.join(d, name))
                if real and os.path.isfile(real):
                    if link: unresolved.add(("LINK", name, tree.rel(f)))
                    todo.append(real); break
            else:
                if q == b'"': unresolved.add(("none", name, tree.rel(f)))

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("repo"); ap.add_argument("--config", default="Release")
    ap.add_argument("--solution", action="append"); ap.add_argument("--includes", action="store_true")
    ap.add_argument("--list", action="store_true", help="print every file found (with --includes: headers too)")
    ap.add_argument("--unresolved", action="store_true"); a = ap.parse_args()
    tree = Tree(a.repo); win = os.path.join(tree.root, "platform/windows")
    subs = re.findall(r"^\s*path = (.+)$", open(os.path.join(tree.root, ".gitmodules")).read(), re.M)
    bad = checked = 0; done = {}; used = {}; allfiles = set(); links = set(); loose = set()
    def use(p, who):
        r = tree.rel(p); allfiles.add(p)
        for s in subs:
            if (r + "/").startswith(s + "/"): used.setdefault(s, {}).setdefault(who, set()).add(r)
    for sln in a.solution or SOLUTIONS:
        for rel, cfg, plat in solution(os.path.join(win, sln), a.config):
            key = (rel, cfg)
            if key in done: continue
            path, _ = tree.find(os.path.join(win, rel))
            if not path: print("MISSING project %s named by %s" % (rel, sln)); bad += 1; continue
            p = done[key] = Project(tree, path, win, cfg, plat)
            who = "%s [%s]" % (rel, cfg)
            for raw, f, real, link in p.imports:
                checked += 1
                if not real: print("MISSING import %s in %s (%s)" % (raw, tree.rel(f), who)); bad += 1
            for kind, inc, meta, f in p.items:
                if kind not in NEEDED | LISTED: continue
                if inc == "None" and kind == "ProjectReference": continue
                checked += 1
                full = p.abs(inc)
                if "*" in inc:
                    if not glob.glob(full): print("note: no file matches %s %s (%s)" % (kind, inc, who))
                    continue
                real, link = tree.find(full)
                off = meta.get("ExcludedFromBuild", "").strip().lower() == "true"
                if link: links.add((inc, who))
                if not real:
                    need = kind in NEEDED and not off
                    print("%s %s %s (%s)%s" % ("MISSING" if need else "note: absent", kind, inc, who, " excluded" if off else ""))
                    bad += need
                    continue
                if not off: use(real, who)
            # folders and libraries
            dirs = []
            sets = {meta.get("AdditionalIncludeDirectories", "") for k, _, meta, _ in p.items if k in ("ClCompile", "ResourceCompile")}
            sets.add(p.props.get("includepath", ""))
            for d in dict.fromkeys(x.strip() for s in sorted(sets) for x in s.split(";") if x.strip() and "%(" not in x):
                full = p.abs(d); real, link = tree.find(full)
                gen = re.search(r"Generated Files|/Bin/", full)
                if not real and not gen and not re.match(r"^/", d): print("note: include folder %s does not exist (%s)" % (d, who))
                if link: links.add((d, who))
                dirs.append(real or full)
            for tool in ("Link", "Lib"):
                d = p.defs.get(tool, {})
                ld = [x for x in d.get("AdditionalLibraryDirectories", "").split(";") if x.strip()]
                for x in ld:
                    full = p.abs(x)
                    if re.search(r"/(Bin|Release|Debug)[^/]*(/|$)", full) or not re.search(r"external|platform", full): continue
                    checked += 1; real, link = tree.find(full)
                    if not real or not os.listdir(real): print("MISSING library folder %s (%s)" % (x, who)); bad += 1
                    else: use(real, who)
                for lib in filter(None, (x.strip() for x in d.get("AdditionalDependencies", "").split(";"))):
                    hit = [tree.find(p.abs(x + "/" + lib))[0] for x in ld]
                    if any(hit): [use(h, who) for h in hit if h]
                    elif ld: loose.add((lib, who))
            # files the build events copy out of the repository
            for ev in ("PreBuildEvent", "PostBuildEvent"):
                for line in p.defs.get(ev, {}).get("Command", "").splitlines():
                    m = re.match(r'\s*(?:x?copy)\s+(?:/\w+\s+)*"([^"]+)"', line, re.I)
                    if not m or re.search(r"/Bin/|\\Bin\\|redist", m.group(1)): continue
                    src = p.abs(m.group(1))
                    if p.props.get("intdir", "\0") in m.group(1) or not m.group(1).startswith(".."): continue
                    checked += 1
                    base = os.path.dirname(src) if "*" in src else src
                    real, link = tree.find(base)
                    if real and "*" in src and not glob.glob(os.path.join(real, os.path.basename(src))): real = None
                    if real and os.path.isdir(real) and not os.listdir(real): real = None
                    if not real: print("MISSING %s copies %s (%s)" % (ev, m.group(1), who)); bad += 1
                    else:
                        use(real, who + " " + ev)
                        if link: links.add((m.group(1), who))
            # pictures and manifests named inside the .rc files
            for kind, inc, meta, f in p.items:
                if kind != "ResourceCompile" or meta.get("ExcludedFromBuild", "").strip().lower() == "true": continue
                rc, _ = tree.find(p.abs(inc))
                if not rc: continue
                data = open(rc, "rb").read()
                if data[:2] == b"\xff\xfe": data = data.decode("utf-16").encode("utf8")
                for typ, name in RC.findall(data):
                    name = name.decode("utf8", "replace").replace("\\\\", "/").replace("\\", "/")
                    checked += 1
                    hits = [tree.find(os.path.join(d, name)) for d in [os.path.dirname(rc), p.dir] + dirs]
                    hits = [h for h in hits if h[0]]
                    if not hits: print("MISSING %s %s named by %s (%s)" % (typ.decode(), name, inc, who)); bad += 1
                    elif hits[0][1]: links.add((name, who))
            if a.includes:
                for kind, inc, meta, f in p.items:
                    if kind not in ("ClCompile", "ResourceCompile") or meta.get("ExcludedFromBuild", "").strip().lower() == "true": continue
                    real, _ = tree.find(p.abs(inc))
                    if not real: continue
                    seen = set(); un = set()
                    scan(tree, real, dirs, seen, un)
                    for s in seen: use(s, who); allfiles.add(s)
                    for k, n, frm in un:
                        if k == "LINK": links.add((n, frm))
                        elif a.unresolved: loose.add((n, frm))
    for f in ["bin/rcc.lua", "bin/lua2c.lua", "external/loop-2.3-beta/lua/precompiler.constant.lua", "platform/windows/Build.Tools/LuaToCppFile.bat"]:
        checked += 1; real, link = tree.find(os.path.join(tree.root, f))
        if not real: print("MISSING %s (step that turns Lua into C++)" % f); bad += 1
        elif link: links.add((f, "Lua step"))
    print("\nprojects x configuration: %d, paths checked: %d, missing: %d" % (len(done), checked, bad))
    print("through a symbolic link: %d" % len(links)); [print("  ", *l) for l in sorted(links)]
    print("libraries with no folder of their own, or unresolved quotes:"); [print("  ", *l) for l in sorted(loose)]
    print("submodules read%s:" % (" (includes followed, #if ignored)" if a.includes else ""))
    for s in subs:
        n = set().union(*used[s].values()) if s in used else set()
        print("  %-40s %4d files  %s" % (s, len(n), "; ".join(sorted(used.get(s, {}))[:6])))
    if a.list:
        for f in sorted(allfiles): print("FILE", tree.rel(f))
    if a.includes:
        top = {}
        for f in allfiles: top.setdefault("/".join(tree.rel(f).split("/")[:3 if tree.rel(f).startswith("platform/") else 2]), []).append(f)
        print("folders read:"); [print("  %-40s %d" % (k, len(v))) for k, v in sorted(top.items())]
    return 1 if bad else 0

if __name__ == "__main__": sys.exit(main())
