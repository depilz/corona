#!/usr/bin/env python3
"""A stand-in for the Simulator binary in `lua-api-suite.py selftest`.

Takes the Simulator's arguments, reads stub.txt from the folder of the -project main.lua and prints its lines.
A line starting with "!" is acted out instead:

    !start      SUITE START <case>, the case named in suite_env.lua
    !env        CHECK lines with LC_ALL, TZ, the arguments (the project path shortened to main.lua) and the
                project's files
    !fetch      CHECK lines with the body and the status of GET requests to the runner's HTTP server
    !where      INFO with the server port, the project dir and this executable
    !bundle     CHECK with LSUIElement of the .app this executable is in
    !exit <n>   exit with status n
    !signal <n> send itself signal n
    !sleep <s>  sleep s seconds

It exits 0 after the last line. With STUB_PID_FILE set it first writes its pid there.
"""

import os
import plistlib
import re
import signal
import sys
import time
import urllib.error
import urllib.request


def escape(text):
    return text.replace("\\", "\\\\").replace("\n", "\\n").replace("\r", "\\r").replace("\t", "\\t")


def suite_env(project):
    with open(os.path.join(project, "suite_env.lua"), encoding="utf-8") as f:
        text = f.read()
    return re.search(r'case = "([^"]*)"', text).group(1), int(re.search(r"port = (\d+)", text).group(1))


def fetch(url):
    try:
        with urllib.request.urlopen(url, timeout=5) as reply:
            return reply.status, reply.read().decode("utf-8")
    except urllib.error.HTTPError as e:
        return e.code, ""


def act(word, arg, argv, project):
    case, port = suite_env(project)
    if word == "start":
        print(f"SUITE START {case}")
    elif word == "env":
        main_lua = os.path.join(project, "main.lua")
        args = " ".join("main.lua" if a == main_lua else a for a in argv[1:])
        print(f"SUITE CHECK env.LC_ALL={os.environ.get('LC_ALL')}")
        print(f"SUITE CHECK env.TZ={os.environ.get('TZ')}")
        print(f"SUITE CHECK args={args}")
        print(f"SUITE CHECK files={','.join(sorted(os.listdir(project)))}")
    elif word == "fetch":
        status, body = fetch(f"http://127.0.0.1:{port}/fixture.txt")
        print(f"SUITE CHECK fixture.status={status}")
        print(f"SUITE CHECK fixture.body={escape(body)}")
        print(f"SUITE CHECK missing.status={fetch(f'http://127.0.0.1:{port}/missing.txt')[0]}")
    elif word == "where":
        print(f"SUITE INFO port={port} project={project} executable={os.path.abspath(argv[0])}")
    elif word == "bundle":
        plist = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(argv[0]))), "Info.plist")
        with open(plist, "rb") as f:
            print(f"SUITE CHECK bundle.LSUIElement={plistlib.load(f).get('LSUIElement')}")
        print(f"SUITE INFO executable={os.path.abspath(argv[0])}")
    elif word == "exit":
        sys.stdout.flush()
        os._exit(int(arg))
    elif word == "signal":
        sys.stdout.flush()
        os.kill(os.getpid(), int(arg))
    elif word == "sleep":
        time.sleep(float(arg))


def main(argv):
    if os.environ.get("STUB_PID_FILE"):
        with open(os.environ["STUB_PID_FILE"], "w", encoding="utf-8") as f:
            f.write(str(os.getpid()))
    project = os.path.dirname(argv[argv.index("-project") + 1])
    with open(os.path.join(project, "stub.txt"), encoding="utf-8") as f:
        lines = f.read().splitlines()
    for line in lines:
        if line.startswith("!"):
            word, _, arg = line[1:].partition(" ")
            act(word, arg, argv, project)
        else:
            print(line)
        sys.stdout.flush()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
