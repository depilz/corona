# Rendering checks

Checks for rendering problems that only show on real hardware and a real screen. Each one can fail on a build
without its fix. They run by hand: no CI job runs them, because hosted runners are not shown to reproduce these
problems. CI and physical devices are untested by this suite.

```
python3 .github/scripts/rendering-checks.py <command> ...
python3 .github/scripts/rendering-checks.py selftest
```

Every command prints one line per result and a summary line. Exit 0: every result passed. Exit 1: one failed.
Exit 2: the check could not run; that is never a pass.

## capture

```
python3 .github/scripts/rendering-checks.py capture "<Corona Simulator.app>/Contents/MacOS/Corona Simulator" --background
```

Runs `capture/` in the macOS Simulator, 5 passes by default (`--passes N`). The project calls
`display.captureScreen()` and `display.captureBounds()` alternately, one per timer tick, 200 times. A pass needs
exit 0, the `DONE 200` line and no new crash report of the Simulator in `~/Library/Logs/DiagnosticReports`.
A build without the fix crashes in most passes on Apple silicon, so one clean pass alone proves little.

The Simulator always runs as a signed copy of its `.app` with its own bundle id, so the original app and its saved
preferences are left alone. `--background` keeps the copy out of the Dock. The copy still opens a window: leave it
on screen, the crash is in drawing it. Run one Simulator at a time.
