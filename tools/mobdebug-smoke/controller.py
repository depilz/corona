#!/usr/bin/env python3
# Usage: controller.py <folder main.lua was compiled from> [--line 15] [--local total] [--host 127.0.0.1] [--port 8172]
#        [--timeout 60]; then run main.lua (Simulator: -allowLuaExit YES; Android: adb reverse tcp:8172 tcp:8172).
import argparse
import re
import socket
import sys


def fail(message):
    print(message)
    sys.exit(1)


def expect_ok(reader, command):
    reply = reader.readline().decode().rstrip("\r\n")
    if reply != "200 OK":
        fail(f"unexpected reply to {command}: {reply!r}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("folder")
    parser.add_argument("--line", type=int, default=15)
    parser.add_argument("--local", dest="name", default="total")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8172)
    parser.add_argument("--timeout", type=float, default=60)
    args = parser.parse_args()

    server = socket.create_server((args.host, args.port))
    server.settimeout(args.timeout)
    try:
        client, _ = server.accept()
    except socket.timeout:
        fail(f"no client connected within {args.timeout:g} s")
    client.settimeout(args.timeout)
    reader = client.makefile("rb")

    def send(command):
        client.sendall((command + "\n").encode())

    try:
        send(f"BASEDIR {args.folder.rstrip('/')}/")
        expect_ok(reader, "BASEDIR")
        send(f"SETB main.lua {args.line}")
        expect_ok(reader, "SETB")
        send("RUN")
        expect_ok(reader, "RUN")
        paused = reader.readline().decode().rstrip("\r\n")
        match = re.match(r"^20[23] Paused (.+) (\d+)", paused)
        if not match:
            fail(f"no pause at main.lua:{args.line}: {paused or 'the client closed the connection'}")
        file, line = match.group(1), int(match.group(2))
        if file.lower() != "main.lua" or line != args.line:
            fail(f"paused at {file}:{line}, not at main.lua:{args.line}")

        send(f"EXEC return {args.name}")
        reply = reader.readline().decode()
        size = re.match(r"^200 OK (\d+)", reply)
        if not size:
            fail(f"unexpected reply to EXEC: {reply.strip()!r}")
        # The value comes back as a serialized Lua table: do local _={"42"};return _;end
        value = re.search(r'\{"((?:[^"\\]|\\.)*)"', reader.read(int(size.group(1))).decode())
        print(f"BREAKPOINT HIT {file}:{line} {args.name}={value.group(1) if value else '?'}")

        send("RUN")
        expect_ok(reader, "RUN")
        rest = reader.readline().decode().strip()
        if rest:
            fail(f"paused again instead of running to the end: {rest}")
    except socket.timeout:
        fail(f"no reply from the client within {args.timeout:g} s")
    sys.exit(0)


if __name__ == "__main__":
    main()
