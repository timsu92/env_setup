#!/usr/bin/env python3
"""Wait for test processes (including reparented children) to stop touching fixtures."""
import argparse
import os
from pathlib import Path
import signal
import time


def processes():
    result = {}
    for path in Path("/proc").iterdir():
        if not path.name.isdecimal():
            continue
        try:
            if path.stat().st_uid != os.getuid():
                continue
            fields = (path / "stat").read_text().rsplit(") ", 1)[1].split()
            if fields[0] in ("Z", "X"):
                continue
            args = (path / "cmdline").read_bytes().split(b"\0")
            result[int(path.name)] = (int(fields[1]), fields[19], args)
        except (OSError, IndexError, ValueError):
            continue
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--terminate", action="store_true")
    parser.add_argument("--match", action="append", default=[])
    parser.add_argument("pid", type=int, nargs="*")
    options = parser.parse_args()
    matches = {os.fsencode(arg) for arg in options.match}
    tracked = {}
    signalled = set()
    deadline = time.monotonic() + 15
    while True:
        table = processes()
        for pid, (_, start, args) in table.items():
            if pid != os.getpid() and (matches.intersection(args) or pid in options.pid):
                tracked.setdefault(pid, start)
        active = {pid for pid, start in tracked.items() if pid in table and table[pid][1] == start}
        if options.terminate:
            # Include children before signalling their parents, which may orphan them.
            while True:
                children = {pid for pid, (parent, _, _) in table.items() if parent in active} - active
                if not children:
                    break
                for pid in children:
                    tracked[pid] = table[pid][1]
                active.update(children)
            for pid in active - signalled:
                try:
                    os.kill(pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
                signalled.add(pid)
        if not active:
            return 0
        if time.monotonic() >= deadline:
            print("FAIL cleanup: test processes still running", sorted(active))
            return 1
        time.sleep(0.05)


if __name__ == "__main__":
    raise SystemExit(main())
