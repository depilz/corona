#!/usr/bin/env python3
"""public-text-check: fail when text bound for a public repository matches a private pattern list.

The script itself holds no patterns. The list comes from --patterns FILE or from the
PUBLIC_TEXT_PATTERNS environment variable (the list's content), so the list can stay out of
the repository that runs the check.

Pattern list format, one entry per line ('#' starts a comment line, blank lines are skipped):

    <category> <regex>      a hit when <regex> matches (Python re; use (?i) for case-insensitive)
    allow <regex>           a match whose whole text matches <regex> is not a hit

Modes:

    text [--label L] [FILE ...]          check files, or stdin when no file is given
    range <git-dir> <base> <head> [--title T] [--body B | --body-file F] [--branch NAME]
                                         check the commits base..head (messages, author and
                                         committer), plus an optional PR title, body and branch
    pr <owner/repo> <number> [...]       check open or closed PRs through gh: title, body,
                                         head branch and commits
    open-prs <owner/repo>                check every open PR
    repo <owner/repo>                    open PRs, branch and tag names, issue titles and bodies
    selftest <dir>                       <dir>/leak/* must each hit, <dir>/clean/* must not;
                                         a fixture whose first line is '#expect: c1 c2' must
                                         hit those categories. Patterns: --patterns, else
                                         <dir>/patterns.

Options (before the mode):

    --patterns FILE    the pattern list (else $PUBLIC_TEXT_PATTERNS)
    --redact           never print matched text, only category and place (for public logs)

Exit: 0 clean, 1 hits (or a selftest failure), 2 cannot check (no pattern list, a bad
pattern, a failed git or gh call). Anything but 0 means "not shown clean".
"""

import json
import os
import re
import subprocess
import sys

GH_COMMIT_CAP = 250  # the pulls/<n>/commits endpoint returns at most 250 commits


class CheckError(Exception):
    pass


# ---------------------------------------------------------------- pattern list

def load_patterns(text, origin):
    rules, allows = [], []
    for n, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            raise CheckError(f"{origin}: line {n}: expected '<category> <regex>'")
        cat, rx = parts
        try:
            compiled = re.compile(rx)
        except re.error as e:
            raise CheckError(f"{origin}: line {n}: bad regex ({e.msg})")
        (allows if cat == "allow" else rules).append((cat, compiled))
    if not rules:
        raise CheckError(f"{origin}: no patterns")
    return rules, allows


def patterns_from(args_file):
    if args_file:
        try:
            with open(args_file, encoding="utf-8") as f:
                return load_patterns(f.read(), args_file)
        except OSError as e:
            raise CheckError(f"cannot read pattern list {args_file}: {e.strerror}")
    env = os.environ.get("PUBLIC_TEXT_PATTERNS", "")
    if env.strip():
        return load_patterns(env, "$PUBLIC_TEXT_PATTERNS")
    raise CheckError("no pattern list: pass --patterns FILE or set PUBLIC_TEXT_PATTERNS")


# ---------------------------------------------------------------- matching

def scan(sources, patterns):
    """sources: list of (label, text). Returns hits: (label, line_no, category, match, line)."""
    rules, allows = patterns
    hits = []
    for label, text in sources:
        for n, line in enumerate((text or "").splitlines(), 1):
            for cat, rx in rules:
                for m in rx.finditer(line):
                    if not m.group(0):
                        continue
                    if any(a.fullmatch(m.group(0)) for _, a in allows):
                        continue
                    hits.append((label, n, cat, m.group(0), line))
    return hits


def report(hits, n_sources, redact, out=sys.stdout):
    for label, n, cat, match, line in hits:
        if redact:
            print(f"HIT {cat}: {label}, line {n}", file=out)
        else:
            shown = line.strip()
            if len(shown) > 160:
                shown = shown[:157] + "..."
            print(f"HIT {cat}: {label}, line {n}: {match!r}\n    {shown}", file=out)
    if hits:
        places = len({h[0] for h in hits})
        print(f"public-text-check: {len(hits)} hit(s) in {places} of {n_sources} text(s)", file=out)
    else:
        print(f"public-text-check: clean ({n_sources} text(s))", file=out)


# ---------------------------------------------------------------- inputs

def run(cmd, cwd=None):
    try:
        p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, encoding="utf-8",
                           errors="replace")
    except OSError as e:
        raise CheckError(f"cannot run {cmd[0]}: {e.strerror}")
    if p.returncode != 0:
        raise CheckError(f"{' '.join(cmd[:3])} ... failed: {p.stderr.strip()[:300]}")
    return p.stdout


def git_commits(git_dir, base, head):
    fmt = "%H%x00Author: %an <%ae>%nCommitter: %cn <%ce>%n%B%x1e"
    out = run(["git", "-C", git_dir, "log", "--no-color", f"--format={fmt}", f"{base}..{head}"])
    sources = []
    for rec in out.split("\x1e"):
        rec = rec.strip("\n")
        if not rec:
            continue
        sha, _, body = rec.partition("\x00")
        sources.append((f"commit {sha[:12]}", body))
    return sources


def gh_json(args):
    out = run(["gh"] + args)
    return json.loads(out) if out.strip() else None


def gh_pages(path):
    out = run(["gh", "api", "--paginate", "--slurp", path])
    pages = json.loads(out) if out.strip() else []
    return [item for page in pages for item in page]


def pr_sources(repo, number):
    pr = gh_json(["api", f"repos/{repo}/pulls/{number}"])
    commits = gh_pages(f"repos/{repo}/pulls/{number}/commits?per_page=100")
    if len(commits) >= GH_COMMIT_CAP:
        raise CheckError(f"{repo}#{number}: {len(commits)} commits, the API may cut the list; "
                         "check it with the range mode on a local clone")
    tag = f"#{number}"
    sources = [(f"{tag} title", pr.get("title") or ""),
               (f"{tag} body", pr.get("body") or ""),
               (f"{tag} branch name", (pr.get("head") or {}).get("ref") or "")]
    for c in commits:
        info = c.get("commit") or {}
        a, k = info.get("author") or {}, info.get("committer") or {}
        text = (f"Author: {a.get('name', '')} <{a.get('email', '')}>\n"
                f"Committer: {k.get('name', '')} <{k.get('email', '')}>\n"
                f"{info.get('message', '')}")
        sources.append((f"{tag} commit {c.get('sha', '')[:12]}", text))
    return sources


def open_pr_numbers(repo):
    prs = gh_json(["pr", "list", "-R", repo, "--state", "open", "--limit", "1000",
                   "--json", "number"]) or []
    return sorted(p["number"] for p in prs)


def repo_name_sources(repo):
    sources = []
    for b in gh_pages(f"repos/{repo}/branches?per_page=100"):
        sources.append((f"branch {b['name']}", b["name"]))
    for t in gh_pages(f"repos/{repo}/tags?per_page=100"):
        sources.append((f"tag {t['name']}", t["name"]))
    issues = gh_json(["issue", "list", "-R", repo, "--state", "all", "--limit", "1000",
                      "--json", "number,title,body"]) or []
    for i in issues:
        sources.append((f"issue #{i['number']} title", i["title"]))
        sources.append((f"issue #{i['number']} body", i.get("body") or ""))
    return sources


# ---------------------------------------------------------------- modes

def selftest(directory, patterns_file, redact):
    pfile = patterns_file or os.path.join(directory, "patterns")
    patterns = patterns_from(pfile)
    failures, total = 0, 0
    for kind in ("leak", "clean"):
        folder = os.path.join(directory, kind)
        if not os.path.isdir(folder):
            raise CheckError(f"selftest: {folder} is missing")
        for name in sorted(os.listdir(folder)):
            path = os.path.join(folder, name)
            if name.startswith(".") or not os.path.isfile(path):
                continue
            total += 1
            with open(path, encoding="utf-8", errors="replace") as f:
                text = f.read()
            expect = []
            first, _, rest = text.partition("\n")
            if first.startswith("#expect:"):
                expect = first[len("#expect:"):].split()
                text = rest
            hits = scan([(name, text)], patterns)
            cats = {h[2] for h in hits}
            if kind == "leak":
                missing = [c for c in expect if c not in cats]
                ok = bool(hits) and not missing
                why = "no hit" if not hits else f"missing {' '.join(missing)}"
            else:
                ok = not hits
                why = "hit " + " ".join(sorted(cats))
            print(f"{'PASS' if ok else 'FAIL'} {kind}/{name}" + ("" if ok else f": {why}"))
            if not ok:
                failures += 1
                if hits and not redact:
                    report(hits, 1, False)
    if total == 0:
        raise CheckError("selftest: no fixtures")
    print(f"selftest: {total - failures} of {total} fixtures pass")
    return 0 if failures == 0 else 1


USAGE = __doc__


def take(rest, flag):
    """Remove '<flag> <value>' from a mode's arguments and return the value (None if absent)."""
    if flag in rest:
        i = rest.index(flag)
        if i + 1 >= len(rest):
            raise CheckError(f"{flag} needs a value")
        value = rest[i + 1]
        del rest[i:i + 2]
        return value
    return None


def many_prs(repo, numbers, errors):
    """Sources of several PRs; a PR that cannot be read is listed in errors, the rest go on."""
    sources = []
    for n in numbers:
        try:
            sources += pr_sources(repo, n)
        except CheckError as e:
            errors.append(str(e))
    return sources


def main(argv):
    argv = list(argv)
    patterns_file, redact = None, False
    while argv and argv[0].startswith("-"):
        opt = argv.pop(0)
        if opt in ("-h", "--help"):
            print(USAGE)
            return 0
        if opt == "--redact":
            redact = True
        elif opt == "--patterns":
            if not argv:
                raise CheckError("--patterns needs a file")
            patterns_file = argv.pop(0)
        else:
            raise CheckError(f"unknown option {opt} (see --help)")
    if not argv:
        raise CheckError("no mode given (see --help)")
    mode, rest = argv[0], argv[1:]

    if mode == "selftest":
        if len(rest) != 1:
            raise CheckError("usage: selftest <dir>")
        return selftest(rest[0], patterns_file, redact)

    patterns = patterns_from(patterns_file)
    errors = []
    if mode == "text":
        label = take(rest, "--label") or "text"
        if rest:
            sources = []
            for p in rest:
                try:
                    with open(p, encoding="utf-8", errors="replace") as f:
                        sources.append((f"{label} {p}" if len(rest) > 1 else label, f.read()))
                except OSError as e:
                    raise CheckError(f"cannot read {p}: {e.strerror}")
        else:
            sources = [(label, sys.stdin.read())]
    elif mode == "range":
        title, body = take(rest, "--title"), take(rest, "--body")
        body_file, branch = take(rest, "--body-file"), take(rest, "--branch")
        if len(rest) != 3:
            raise CheckError("usage: range <git-dir> <base> <head> [--title T] "
                             "[--body B | --body-file F] [--branch NAME]")
        sources = git_commits(*rest)
        if title is not None:
            sources.append(("PR title", title))
        if body_file is not None:
            try:
                with open(body_file, encoding="utf-8", errors="replace") as f:
                    body = f.read()
            except OSError as e:
                raise CheckError(f"cannot read {body_file}: {e.strerror}")
        if body is not None:
            sources.append(("PR body", body))
        if branch is not None:
            sources.append(("branch name", branch))
    elif mode == "pr":
        if len(rest) < 2:
            raise CheckError("usage: pr <owner/repo> <number> [<number> ...]")
        sources = many_prs(rest[0], rest[1:], errors)
    elif mode in ("open-prs", "repo"):
        if len(rest) != 1:
            raise CheckError(f"usage: {mode} <owner/repo>")
        sources = many_prs(rest[0], open_pr_numbers(rest[0]), errors)
        if mode == "repo":
            sources += repo_name_sources(rest[0])
    else:
        raise CheckError(f"unknown mode {mode!r} (see --help)")

    hits = scan(sources, patterns)
    report(hits, len(sources), redact)
    for e in errors:
        print(f"public-text-check: cannot check: {e}", file=sys.stderr)
    if errors:
        return 2
    return 1 if hits else 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except CheckError as e:
        print(f"public-text-check: cannot check: {e}", file=sys.stderr)
        sys.exit(2)
