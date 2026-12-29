# Lua API suite

Small Solar2D projects that call the Lua API and print what it returns. Each one runs headless in the macOS
Simulator, and what it prints is compared with a committed golden file. A change to the engine that changes one of
those values fails the suite.

Files:

- `../scripts/lua-api-suite.py`: the runner.
- `harness.lua`: the case's side. A case requires it to print its values.
- `cases/<case>/`: one case, a Solar2D project with its own `main.lua`.
- `golden/<platform>/<case>.txt`: the values the case must print on that platform, as sorted `name=value` lines.
- `selftest/`: the runner's own test: cases for a stub simulator, and their goldens.

## What `run` does

`lua-api-suite.py run --simulator <binary> [case ...]` runs every case, or the named ones, one Simulator process per
case:

1. Starts one HTTP server on `127.0.0.1`, on a free port, for the whole run. It serves `golden\n` at `/fixture.txt`.
2. For each case, copies its folder into a temporary dir, with `harness.lua` and a generated `suite_env.lua` (the case
   name and the server's port).
3. Launches the Simulator on that copy with `-ApplePersistenceIgnoreState YES -no-console YES -allowLuaExit YES`,
   then the case's own launch arguments when it has an `args` file (see "Adding a case"), with `LC_ALL=C` and
   `TZ=UTC`, under a 30 s alarm (`--alarm` changes it). It never passes `-skin`. Without `--background`, the Simulator
   saves its window position in its preferences, as it always does.
4. Reads the `SUITE` lines the case printed, and compares its `CHECK` lines with `golden/<platform>/<case>.txt`. A
   mismatch prints a diff.
5. Removes the temporary dir and the sandbox folder the Simulator made for the copy, also on failure.

Each case ends with one outcome:

- PASS: exit 0, a `DONE` line, and `CHECK` lines equal to the golden file;
- FAIL: a golden mismatch, no golden file, a Lua error, a non-zero exit, no `DONE` line, or a repeated or malformed
  `CHECK` line. In a run of every case, a golden file whose case is gone is also a FAIL;
- CRASH: exit 139, or any signal;
- HANG: the alarm fired;
- UNTESTED: the case cannot run on this platform. It is reported as "untested by this suite" and never counts as PASS.

The last lines count each outcome and name the untested and the failed cases.

Exit codes:

- 0: no case is FAIL, CRASH or HANG;
- 1: at least one is;
- 2: it could not check: no Simulator binary, no cases, an unknown case, a failed `--background` copy, or every case
  UNTESTED.

## Running it by hand

From the repository root, with a built Simulator:

```sh
python3 .github/scripts/lua-api-suite.py run --background \
    --simulator "<path>/Corona Simulator.app/Contents/MacOS/Corona Simulator"

# only some cases
python3 .github/scripts/lua-api-suite.py run --background --simulator <binary> timer network

# the runner's own test, against a stub simulator; needs no Simulator
python3 .github/scripts/lua-api-suite.py selftest
```

On a Mac someone is using, run with `--background`. Without it, the Simulator comes to the front once per case.
`--background` copies the Simulator's `.app` into the run's temporary dir, marks the copy `LSUIElement` (no Dock icon,
not brought to the front at launch), signs it ad hoc, runs the copy and removes it at the end. Output and exit codes are
the same as the app's. The copy has its own bundle id, so it neither reads nor changes the Simulator's saved
preferences. It runs on macOS only, and a copy or signature that fails stops the run with exit 2; it never falls back
to the app itself.

`selftest` checks every outcome, a case's `args` file, `--record`, a golden with no case, a run where every case is
UNTESTED, two runs at once, a missing Simulator, a run stopped midway and, on macOS, `--background`. It exits 0 when
every expectation holds.

## Recording goldens

`run --record` writes the golden files from the run instead of comparing them. It writes a golden only for a case
that ended PASS-shaped (exit 0, a `DONE` line, well-formed `CHECK` lines), and only after the last case ended: a run
stopped midway writes none. A run without `--record` never writes a golden. A case with no `CHECK` lines gets an empty
golden and passes from then on, which is right only for a crash case.

Run `--record` only for a new case or a case you changed on purpose, and name those cases on the command line. Read
the new golden before committing it. A golden that changes for an existing case is a change in what the engine
returns: the PR says why it changed.

## Adding a case

1. Make `cases/<case>/`, named after the API it covers (letters, digits, `_` and `-`), with a `main.lua`:

   ```lua
   local suite = require("harness")
   suite.run(function()
       suite.check("display.contentWidth", display.contentWidth)
       suite.wait(function(resume) timer.performWithDelay(1, resume) end)
       suite.checkNear("rect.xMin", rect.contentBounds.xMin, 1e-4)
   end)
   ```

   - `suite.check(name, value)` prints a value that is compared. Names have no space and no `=`, and appear once per
     case. Values are numbers, strings, booleans or nil. Whole numbers print as integers and other numbers with 17
     significant digits; `\`, newlines, carriage returns and tabs in text are escaped.
   - `suite.checkNear(name, value, eps)` prints the value rounded to the epsilon's decimals (`1e-4` prints 4).
   - `suite.info(text)` prints a line that is not compared, for values that differ between runs or machines.
   - `suite.wait(start)` calls `start(resume)` and waits until `resume` is called, for timers, transitions, audio and
     network listeners.
   - The case ends when its function returns, or on `suite.done()`. Any Lua error, also in a listener, ends it with
     exit 1. The harness sets the audio master volume to 0 before the case runs.
   - `suite.server` is the address of the run's HTTP server (`suite.server .. "fixture.txt"`).
2. Put the files the case reads (a small image, a short sound) in its folder, and a `config.lua` when it checks
   display values (the cases use letterbox 320x480). Keep fixtures small.
3. Check only values that are the same on every run of the same engine on the platform; see the next section.
4. Run it with `--record`, read the golden, then run it again without `--record`: it must PASS.

A case that can run only on some platforms names them in a `case.lua` beside its `main.lua`, holding one line:

```lua
platforms = { "android" }
```

The Mac run then reports it UNTESTED, never PASS.

A case that tests behaviour only a launch option turns on lists its own launch arguments in an `args` file beside its
`main.lua`, one argument per line. The Simulator gets them in that order, after the runner's own arguments and before
`-project`; empty lines are skipped, and a line is passed whole, spaces included. For example, a case that needs the
Simulator to restart when a project file changes:

```
-relaunchSimulatorOptionForResourceChangeNotification
1
```

A case without an `args` file launches with the runner's arguments only. The file is copied into the case's project
with the rest of its folder.

## Values a case does not check

A golden holds only values that the same engine prints the same way on every run on that platform. Left out:

- display values that depend on the Simulator skin: `contentScale`, the `pixel*`, `actualContent*`, `screenOrigin*`,
  `viewable*` and `safe*` values, `statusBarHeight`, `imageSuffix`, and the model and platform from `system.getInfo`.
  The skin comes from the Simulator's saved preferences, which differ between Macs, and the runner does not pin one.
  `contentWidth`, `contentHeight`, `contentCenterX` and `contentCenterY` under a letterbox config do not depend on it.
  `safeScreenOriginY` also changes between launches of the same Simulator.
- the size of text objects: it depends on the platform's fonts;
- frame counts and tick numbers: how many frames a timer or a transition takes depends on the frame rate. Check fire
  counts, order and final values instead;
- the order in which timers with the same delay fire: it depends on whether the clock moved between the calls that
  made them;
- wall times;
- `network.canDetectNetworkStatusChanges`: it differs by platform;
- the response text of a failed network request: it is the operating system's localized message. Print it with
  `suite.info`.

## Fixes add their case

Every fork fix adds the case that reproduces its bug to this suite, in the same PR: a `cases/<case>/` folder and its
golden file. When it cannot, the PR says why not.

- A fix for a crash adds a case that must exit 0: before the fix, it crashed.
- A case that can only run on a device is marked with its `case.lua` (above). The Mac run reports it UNTESTED, never
  PASS, and so does the PR until the case has run on a device.
- Security fixes add their case when they are published.
- A golden is recorded only for a new case or one changed on purpose, and a changed golden is explained in the PR.

## On phones

The cases are plain Solar2D projects, so they also run on a phone: the harness prints with `print`, and its `SUITE`
lines reach the device log (`adb logcat -s Corona` on Android). No device runner exists yet: the phone part is
untested by this suite. When one exists, device goldens go in `golden/android/` and `golden/ios/`.

## Not in CI

No workflow runs this suite yet: it needs a macOS runner with a built Simulator. Run it by hand before a change to
the engine lands.
