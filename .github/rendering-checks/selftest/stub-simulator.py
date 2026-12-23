#!/usr/bin/env python3
"""Stands in for the Simulator in the rendering-checks selftest.

It records the path it runs from and its .app's bundle id and LSUIElement in $RENDERING_CHECKS_STUB_RECORD, then
behaves as $RENDERING_CHECKS_STUB says: pass, crash, report (a clean exit that leaves a crash report in
$RENDERING_CHECKS_STUB_REPORTS), nodone, lookalike (lines that only look like the DONE line), fail or hang.
"""

import os
import plistlib
import signal
import sys
import time

binary = os.path.abspath(sys.argv[0])
with open(os.path.join(os.path.dirname(os.path.dirname(binary)), "Info.plist"), "rb") as f:
    info = plistlib.load(f)
with open(os.environ["RENDERING_CHECKS_STUB_RECORD"], "a") as f:
    f.write(f"executable {binary}\nbundle {info.get('CFBundleIdentifier')}\nuielement {info.get('LSUIElement')}\n")

mode = os.environ["RENDERING_CHECKS_STUB"]
print("N 20\nN 40", flush=True)
if mode == "crash":
    # SIGKILL, unlike SIGSEGV, leaves no crash report on the machine running the selftest.
    os.kill(os.getpid(), signal.SIGKILL)
if mode == "hang":
    time.sleep(60)
if mode == "lookalike":
    print("DONE 20\nDONE 2000\n DONE 200x", flush=True)
    sys.exit(0)
if mode != "nodone":
    print("DONE 200", flush=True)
if mode == "report":
    reports = os.environ["RENDERING_CHECKS_STUB_REPORTS"]
    open(os.path.join(reports, f"{os.path.basename(binary)}-2026-01-01-000000.ips"), "w").close()
sys.exit(3 if mode == "fail" else 0)
