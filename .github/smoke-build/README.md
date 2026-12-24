# Smoke build

Packages a tiny project with a built engine's CoronaBuilder, as an Android APK and as an iOS simulator app, and checks
what came out. A broken template can package with exit 0 (an app with no executable, an APK with no `libcorona.so`),
so the exit code of CoronaBuilder is not enough: the smoke opens each package.

Files:

- `../scripts/smoke-build.py`: the script.
- `project/`: the project it packages (a `main.lua` that prints one line, and a `build.settings` with no plugins and
  `neverStripDebugInfo = false`).

## What `run` does

`smoke-build.py run <dmg or dir>` takes the Simulator DMG, or a dir that holds `Corona Simulator.app` and `Native/`
side by side (an installed engine):

1. Copies `Corona Simulator.app` and `Native/` into a temporary dir. A DMG is mounted read-only, with no Finder window,
   at a mount point in that dir, and detached right after the copy. Nothing runs from the DMG.
2. Makes a temporary home whose `Library/Application Support/Corona/Native` points at the copied `Native/`, where the
   Android build looks for the engine's libraries.
3. Checks that the active Xcode's iphoneos SDK is listed in the engine's `iOS-SDKs.json`, as CoronaBuilder needs. If it
   is not, it stops here, naming the SDK and the listed ones.
4. Packages `project/` twice with the copied CoronaBuilder:
   - Android, with no certificate: CoronaBuilder signs with the engine's debug keystore;
   - iOS for the simulator, with no certificate: CoronaBuilder signs the app ad hoc. This is the only iOS package
     CoronaBuilder makes with no signing identity, so the device templates are not packaged here.
5. Checks each package:
   - the APK has a `classes*.dex`, `AndroidManifest.xml`, `assets/resource.car`, and, for each of `arm64-v8a`,
     `armeabi-v7a`, `x86` and `x86_64`, every native library `Corona.aar` has for any of them, each a complete ELF file;
   - the app has an `Info.plist`; its `CFBundleExecutable` exists and is a Mach-O file built for `arm64` and `x86_64`
     (`lipo -archs`); `resource.corona-archive` exists; `codesign -v` passes;
   - the app's `resource.corona-archive` has no text `main.lua`: the project's `neverStripDebugInfo = false`
     strips the Lua.

It prints one `smoke-build: ok:` or `smoke-build: FAIL:` line per check. When CoronaBuilder exits non-zero, it prints
the end of its output. The temporary dir is removed at the end, also on failure, and nothing is written into the
checkout.

Exit codes:

- 0: both packages were made and every check passed;
- 1: a check failed, the failed checks are named on the last line;
- 2: it could not check: no JDK or Android SDK, a DMG that does not mount, no engine layout in the dir.

## What it needs

- `JAVA_HOME`: a JDK. The script requires it, but CoronaBuilder uses the Java bundled in `Corona Simulator.app` when
  there is one.
- `ANDROID_HOME`: an Android SDK. CoronaBuilder's Android setup writes the engine's licence file into
  `$ANDROID_HOME/licenses/`.
- `GRADLE_USER_HOME` is passed through, and defaults to `~/.gradle` (the temporary home would otherwise give every run
  an empty Gradle cache). On a machine with no Gradle cache, the Android package downloads Gradle and its libraries;
  a failed download fails the smoke.
- An Xcode, picked as usual by `DEVELOPER_DIR` or `xcode-select`, whose iphoneos SDK the engine's templates list.

## Running it by hand

From the repository root:

```sh
JAVA_HOME=<a JDK> ANDROID_HOME=<an Android SDK> python3 .github/scripts/smoke-build.py run Corona-<year>.<build>.dmg
JAVA_HOME=<a JDK> ANDROID_HOME=<an Android SDK> python3 .github/scripts/smoke-build.py run <dir with Corona Simulator.app and Native>

# the script's own test
JAVA_HOME=<a JDK> ANDROID_HOME=<an Android SDK> python3 .github/scripts/smoke-build.py selftest <dmg or dir>
```

`selftest` copies the engine layout and runs the smoke on copies of it: the unbroken copy must pass, a copy whose iOS
simulator template has no executable must fail the executable check, a copy whose `Corona.aar` has no `libcorona.so`
must fail the `libcorona.so` check, and a copy whose `Corona.aar` has nothing for `arm64-v8a` must fail that ABI's
checks. A dir with no engine layout must be reported as not checkable. It exits 0 when every expectation holds. It
packages eight times, so it takes a few minutes.
