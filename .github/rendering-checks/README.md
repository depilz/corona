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

## lifecycle

```
python3 .github/scripts/rendering-checks.py lifecycle <template.app> [--scenarios 1,...,10] [--logs <folder>]
python3 .github/scripts/rendering-checks.py lifecycle --judge <scenario> <probe.log or screenshot>
```

Checks that the engine presents no frame while the app is in the background, on a template built for the iOS
Simulator (normal or `-angle`). For each scenario it creates a new Simulator device (`xcrun simctl`, default
`--runtime com.apple.CoreSimulator.SimRuntime.iOS-26-5`, `--device-type ...iPhone-17`), installs a copy of the
template with `lifecycle/main.lua` as its project, launches it with `lifecycle/probe.m` injected, drives it, saves
the log and deletes the device. It never opens Simulator.app and plays no sound.

The probe counts presents per application state (`-[EAGLContext presentRenderbuffer:]`, and `-[MGLLayer present]`
on `-angle`) and copies the Lua frame and suspend/resume counts that `main.lua` keeps into its log. Commands reach
it as Darwin notifications (`probe.display`, `probe.vc`, `probe.cover`, `probe.uncover`, `probe.alert`,
`probe.totals`).

| # | Scenario | Must hold |
|---|---|---|
| 1 | Cold launch, no splash | exactly one present, the first frame, before the scene connects; Lua frames run |
| 2 | Cold launch, default splash | the same, so the first frame does not wait for the splash to end |
| 3 | Home for 10 s and back, 3 times | 0 presents in the background; Lua frames run again within 2 s; same process |
| 4 | In the background, `-display` is called | 0 presents in the background |
| 5 | In the background, a view controller is presented and dismissed, then back | 0 presents in the background; Lua frames run again |
| 6 | A system alert up since launch (never active), home and back | 0 presents in the background; Lua gets one suspend and one resume; Lua frames run again |
| 7 | A system alert while running, then a view controller | 0 presents while the alert is up |
| 8 | Default splash and an alert at launch | the scene, not black, is behind the alert (screenshot); the app never becomes active (log) |
| 9 | Default splash and an alert at launch, home before the splash ends, back after 10 s | 0 presents in the background; Lua frames run again |
| 10 | A full-screen view controller is up; home and back; then it is dismissed | Lua frames stay still until it is dismissed, then run (normal template only) |

Scenarios 4 to 7 are the ones a build without the fix fails; the run says something only if such a build fails
them. Scenario 10 guards what already worked: a build without the fix passes it. Leave it out on `-angle`, where a
covered scene runs again on return with or without the fix; there it reads `UNKNOWN`. The alert is a notification
permission request: it cannot be dismissed from the command line, so the alert scenarios start it in a first launch
and run under it in a second one. A launch straight into the background cannot be made here and is not covered.

`--judge` reads a saved log with no device (scenario 8: its screenshot, with the log of the same name beside it). A
scenario the log cannot settle (a step missing, no Lua report, no closing totals because the log is cut or the app
died, an alert that never came up) reads `UNKNOWN` and exits 2, never a pass.

## link

```
python3 .github/scripts/rendering-checks.py link <template folder> ...
```

Checks which frameworks a packaged iOS app loads. When an app has at least one plugin, the packager links its
executable again from the template's `libtemplate.a`, with `Builder.lua` and the framework list in `Defaults.lua`.
For each template folder (as `platform/iphone/build_templates.sh` lays it out: `template.app` and
`libtemplate/libtemplate.a`), the check copies `template.app`, relinks it with this tree's own
`tools/buildsys-ios/libtemplate` files and `bin/mac/lua`, with no plugin, and reads the result with `otool -L` and
`nm -u`. It tells `-angle` from normal by whether the template's own executable loads MetalANGLE, and the SDK from
its `Info.plist`.

An `-angle` output must not load GLKit and must have no undefined `GLK` symbol; a normal output must still load
GLKit. A successful link proves nothing alone: the link allows undefined symbols. Run it on the four templates:
normal and `-angle`, device and simulator. It needs Xcode (`DEVELOPER_DIR` picks one) and no signing.
