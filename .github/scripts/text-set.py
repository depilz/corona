#!/usr/bin/env python3
"""text-set: draw the same texts with two engines on the same machine and compare them. See .github/text-set/README.md.

    project <folder>                    write a copy of the project, to pack for a phone
    mac --simulator <binary> <out>      run the project in a macOS Simulator and collect what it drew
    android --serial <s> --package <p> <out>
                                        the same for an installed app; it empties that app's documents folder, and
                                        needs an emulator that allows `adb root`
    compare <old> <new> [--expect <pattern> ...]
                                        list the texts that differ, and exit 1 if one of them matches no pattern
    check <out> --sides physical|reading
                                        check the side that each line touches, with no second engine

project and mac take --scale <pixels per unit>, --physical (sets physicalTextAlign) and --plant shift|shade.
"""

import argparse
import fnmatch
import multiprocessing
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
import unicodedata
import zlib

PROJECT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "text-set")
PLANTED_ROW = 40
RUN_SECONDS = 900


def fail(message):
    sys.exit(f"text-set: {message}")


# ---------------------------------------------------------------- run

def write_project(folder, args):
    shutil.copytree(PROJECT, folder, ignore=shutil.ignore_patterns("README.md"))
    if args.plant:
        with open(os.path.join(folder, "plant.lua"), "w", encoding="utf-8") as f:
            f.write(f'return {{ row = {PLANTED_ROW}, kind = "{args.plant}" }}\n')
    path = os.path.join(folder, "config.lua")
    with open(path, encoding="utf-8") as f:
        text = f.read()
    line = "local scale, physical = 1, nil\n"
    if line not in text:
        fail("config.lua has no line for the scale and the key")
    with open(path, "w", encoding="utf-8") as f:
        f.write(text.replace(line, f"local scale, physical = {args.scale}, {'true' if args.physical else 'nil'}\n"))


def background_copy(binary, work):
    """A copy of the .app that never comes to the front, with preferences of its own."""
    app = binary.split("/Contents/MacOS/")[0]
    clone = os.path.join(work, os.path.basename(app))
    plist = os.path.join(clone, "Contents", "Info.plist")
    for command in (["cp", "-R", app, clone],
                    ["plutil", "-replace", "LSUIElement", "-bool", "YES", plist],
                    ["plutil", "-replace", "CFBundleIdentifier", "-string", "com.example.text-set.simulator", plist],
                    ["codesign", "-f", "-s", "-", "--deep", clone]):
        subprocess.run(command, check=True, capture_output=True)
    return binary.replace(app, clone, 1)


def run_mac(args):
    work = tempfile.mkdtemp(prefix="text-set-")
    process = None
    try:
        project = os.path.join(work, "text-set")
        write_project(project, args)
        binary = background_copy(os.path.abspath(args.simulator), work)
        log = os.path.join(work, "log.txt")
        with open(log, "w") as f:
            process = subprocess.Popen([binary, "-ApplePersistenceIgnoreState", "YES", "-no-console", "YES",
                                        "-project", os.path.join(project, "main.lua")], stdout=f, stderr=f)
        for _ in range(RUN_SECONDS):
            time.sleep(1)
            with open(log, encoding="utf-8", errors="replace") as f:
                text = f.read()
            if "TEXT SET DONE" in text or process.poll() is not None:
                break
        sandbox = re.search(r"Project sandbox folder:\s+(.+)", text)
        if "TEXT SET DONE" not in text or not sandbox:
            fail("the Simulator did not finish:\n" + "\n".join(text.splitlines()[-20:]))
        sandbox = os.path.expanduser(sandbox.group(1).strip())
        if not os.path.basename(sandbox).startswith("text-set-"):
            fail(f"the Simulator ran another project: {sandbox}")
        shutil.copytree(os.path.join(sandbox, "Documents"), args.out)
        shutil.rmtree(sandbox)
    finally:
        if process and process.poll() is None:
            process.kill()
            process.wait()
        shutil.rmtree(work, ignore_errors=True)
    read_rows(args.out)


def run_android(args):
    def adb(*command, check=True):
        return subprocess.run([args.adb, "-s", args.serial, *command], check=check, capture_output=True, text=True).stdout

    adb("root")
    adb("wait-for-device")
    folder = f"/data/data/{args.package}/app_data"
    adb("shell", "am", "force-stop", args.package)
    adb("shell", "rm", "-rf", folder + "/*")
    adb("shell", "input", "keyevent", "KEYCODE_WAKEUP")
    adb("shell", "wm", "dismiss-keyguard")
    adb("shell", "am", "start", "-W", "-n", args.package + "/com.ansca.corona.CoronaActivity")
    for _ in range(RUN_SECONDS):
        time.sleep(1)
        if "done\t" in adb("shell", f"tail -n 1 {folder}/rows.tsv", check=False):
            break
    else:
        fail("the app did not finish:\n" + adb("logcat", "-d", "-t", "40", "-s", "Corona"))
    adb("pull", folder, args.out)
    adb("shell", "am", "force-stop", args.package)
    read_rows(args.out)


def read_rows(folder):
    """{id: (width, height, baselineOffset, picture path)}, and it fails on a run that is not whole."""
    rows = {}
    with open(os.path.join(folder, "rows.tsv"), encoding="utf-8") as f:
        lines = [line.rstrip("\n").split("\t") for line in f]
    if not lines or lines[-1][0] != "done" or int(lines[-1][1]) != len(lines) - 1:
        fail(f"{folder} holds an unfinished run")
    for number, name, *numbers in lines[:-1]:
        path = os.path.join(folder, number + ".png")
        if name in rows or not os.path.exists(path):
            fail(f"{folder}: {name} is repeated or has no picture")
        rows[name] = (*map(float, numbers), path)
    return rows, tuple(map(float, lines[-1][2:]))


# ---------------------------------------------------------------- pictures

def read_png(path):
    """(width, height, bytes per pixel, rows of bytes) of an 8-bit RGBA or RGB picture."""
    with open(path, "rb") as f:
        data = f.read()
    position, idat = 8, b""
    while position < len(data):
        size, kind = struct.unpack(">I4s", data[position:position + 8])
        body = data[position + 8:position + 8 + size]
        if kind == b"IHDR":
            width, height, depth, color, _, _, interlace = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
        position += size + 12
    if depth != 8 or color not in (2, 6) or interlace:
        fail(f"{path}: not a plain 8-bit picture")
    channels = 4 if color == 6 else 3
    raw, stride = zlib.decompress(idat), width * channels
    rows, above = [], bytearray(stride)
    for y in range(height):
        start = y * (stride + 1)
        method, line = raw[start], bytearray(raw[start + 1:start + 1 + stride])
        for x in range(stride) if method else ():
            left = line[x - channels] if x >= channels else 0
            up = above[x]
            if method == 1:
                add = left
            elif method == 2:
                add = up
            elif method == 3:
                add = (left + up) // 2
            else:
                corner = above[x - channels] if x >= channels else 0
                estimate = left + up - corner
                distance = [(abs(estimate - v), i) for i, v in enumerate((left, up, corner))]
                add = (left, up, corner)[min(distance)[1]]
            line[x] = (line[x] + add) & 255
        rows.append(line)
        above = line
    return width, height, channels, rows


def lit_lines(path, size):
    """[(first, last lit column)] of each line, and the text's width: the picture has a frame of one pixel."""
    width, _, channels, rows = read_png(path)
    blocks, current = [], None
    for row in rows:
        ink = [x - 1 for x, value in enumerate(row[channels - 1::channels]) if value]
        if ink:
            first, last, height = current or (ink[0], ink[-1], 0)
            current = (min(ink[0], first), max(ink[-1], last), height + 1)
        elif current:
            blocks.append(current)
            current = None
    # A low block is not a line: it is a comma or an accent with an empty row between it and its letter.
    return [b[:2] for b in blocks if b[2] > size * 0.4], width - 2


# ---------------------------------------------------------------- compare

def difference(pair):
    old, new = pair
    with open(old, "rb") as a, open(new, "rb") as b:
        if a.read() == b.read():
            return 0
    a, b = read_png(old), read_png(new)
    if a[:3] != b[:3]:
        return -1
    n = a[2]
    return sum(p[i:i + n] != q[i:i + n] for p, q in zip(a[3], b[3]) if p != q for i in range(0, len(p), n))


def compare(args):
    (old, old_scale), (new, new_scale) = read_rows(args.old), read_rows(args.new)
    if old.keys() != new.keys() or old_scale != new_scale:
        fail("the two runs did not draw the same texts at the same scale")
    with multiprocessing.Pool() as pool:
        pixels = pool.map(difference, [(old[n][3], new[n][3]) for n in old], chunksize=32)
    differ = unexpected = 0
    matches = dict.fromkeys(args.expect, 0)
    for name, count in zip(old, pixels):
        a, b = old[name][:3], new[name][:3]
        if not count and a == b:
            continue
        differ += 1
        expected = [pattern for pattern in args.expect if fnmatch.fnmatchcase(name, pattern)]
        unexpected += not expected
        for pattern in expected:
            matches[pattern] += 1
        if not expected or args.verbose:
            what = "another picture size" if count < 0 else f"{count} pixels"
            numbers = "" if a == b else f", width height baseline {a} -> {b}"
            print(f"{'expected' if expected else 'DIFFERS '} {name}: {what}{numbers}")
    for pattern, count in matches.items():
        print(f"text-set: {count} of those that differ match {pattern}")
    print(f"text-set: {len(old)} texts, {differ} differ, {unexpected} of them not expected")
    return 1 if unexpected or not old else 0


# ---------------------------------------------------------------- check

def is_right_to_left(paragraph):
    for character in paragraph:
        kind = unicodedata.bidirectional(character)
        if kind in ("L", "R", "AL"):
            return kind != "L"
    return False


def check_row(job):
    """What is wrong with the side of the text's lines, or None."""
    name, path, size, direction, align, paragraphs, physical = job
    lines, width = lit_lines(path, size)
    if not lines:
        return f"{name}: nothing drawn"
    if direction == "mix":
        if len(lines) != len(paragraphs):
            return f"{name}: {len(lines)} lines for {len(paragraphs)} paragraphs"
        directions = [is_right_to_left(p) for p in paragraphs]
    else:
        directions = [direction == "rtl"] * len(lines)
    for index, ((first, last), rtl) in enumerate(zip(lines, directions)):
        right = align in ("right", "end")
        if rtl and (align in ("start", "end") or not physical):
            right = not right
        gap = width - 1 - last if right else first
        # A full-width mark at the end of a line leaves half of its square empty.
        if gap > size * 0.7:
            return f"{name}: line {index + 1} is {gap} pixels from its side"
    return None


def check(args):
    (rows, scale), texts, jobs = read_rows(args.out), {}, []
    with open(os.path.join(PROJECT, "main.lua"), encoding="utf-8") as f:
        for name, text in re.findall(r'^\t\{ "([a-z-]+)", "(.*)" \},$', f.read(), re.M):
            text = re.sub(r"(?:\\\d{3})+", lambda m: bytes(map(int, m.group()[1:].split("\\"))).decode(), text)
            texts[name] = text.replace("\\n", "\n").replace("\\r", "\r").replace("\\t", "\t")
    for name, (_, _, _, path) in rows.items():
        key, _, size, width, align = name.split(".")[:5]
        # A line that ends in spaces, or is wrapped after one, may leave their width free on either side.
        if width not in ("w180", "w420") or align == "center" or name.endswith(".x2") or key in SKIPPED:
            continue
        paragraphs = [p for p in re.split("\r\n|[\r\n\u2029]", texts[key]) if p.strip()]
        if key.startswith("mix") and (width != "w420" or size == "48"):
            continue
        jobs.append((name, path, int(size) / scale[0], key[:3], align, paragraphs, args.sides == "physical"))
    with multiprocessing.Pool() as pool:
        wrong = [w for w in pool.map(check_row, jobs, chunksize=16) if w]
    for line in wrong:
        print("WRONG    " + line)
    print(f"text-set: {len(jobs)} texts checked, {len(wrong)} with a line on the wrong side")
    return 1 if wrong or not jobs else 0


# Texts with nothing to see, or whose separators are not the end of a paragraph on every system.
SKIPPED = ("ltr-space", "ltr-trailing-space", "mix-cr", "mix-crlf", "mix-line-separator", "mix-paragraph-separator")


def main():
    parser = argparse.ArgumentParser(prog="text-set", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    modes = parser.add_subparsers(dest="mode", required=True)
    options = argparse.ArgumentParser(add_help=False)
    options.add_argument("--scale", type=int, default=1)
    options.add_argument("--physical", action="store_true")
    options.add_argument("--plant", choices=("shift", "shade"))
    options.add_argument("out")
    modes.add_parser("project", parents=[options])
    modes.add_parser("mac", parents=[options]).add_argument("--simulator", required=True)
    android = modes.add_parser("android")
    android.add_argument("--adb", default="adb")
    android.add_argument("--serial", required=True)
    android.add_argument("--package", required=True)
    android.add_argument("out")
    pair = modes.add_parser("compare")
    pair.add_argument("old")
    pair.add_argument("new")
    pair.add_argument("--expect", action="append", default=[], help="a pattern of texts that may differ, such as '*.start'")
    pair.add_argument("--verbose", action="store_true", help="list the expected ones too")
    one = modes.add_parser("check")
    one.add_argument("out")
    one.add_argument("--sides", choices=("physical", "reading"), required=True)
    args = parser.parse_args()
    if args.mode in ("project", "mac", "android") and os.path.exists(args.out):
        fail(f"{args.out} exists")
    if args.mode == "project":
        return write_project(args.out, args)
    return {"mac": run_mac, "android": run_android, "compare": compare, "check": check}[args.mode](args)


if __name__ == "__main__":
    sys.exit(main())
