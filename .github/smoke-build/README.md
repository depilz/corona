# Smoke build

Packages a tiny project with a built engine's CoronaBuilder, as an Android APK, as an iOS simulator app and as a web
app, and checks what came out. A broken template can package with exit 0 (an app with no executable, an APK with no
`libcorona.so`, a web app whose JavaScript does not parse), so the exit code of CoronaBuilder is not enough: the smoke
opens each package.

Files:

- `project/old_names.js`: a JS plugin that `main.lua` loads in the web app before it prints its line. It uses each name an
  older Emscripten gave to plugins; when one is missing or answers wrong, the line is not printed.
- `../scripts/smoke-build.py`: the script.
- `../scripts/package-diff.py`: compares two APKs or two AABs by content, for example the packages two engines made of
  one project (see "Comparing packages" below).
- `project/`: the project it packages (a `main.lua` that prints one line, and a `build.settings` with no plugins).

## What `run` does

`smoke-build.py run <dmg or dir>` takes the Simulator DMG, or a dir that holds `Corona Simulator.app` and `Native/`
side by side (an installed engine):

1. Copies `Corona Simulator.app` and `Native/` into a temporary dir. A DMG is mounted read-only, with no Finder window,
   at a mount point in that dir, and detached right after the copy. Nothing runs from the DMG.
2. Makes a temporary home whose `Library/Application Support/Corona/Native` points at the copied `Native/`, where the
   Android build looks for the engine's libraries.
3. Checks that the active Xcode's iphoneos SDK is listed in the engine's `iOS-SDKs.json`, as CoronaBuilder needs. If it
   is not, it stops here, naming the SDK and the listed ones.
4. Packages `project/` three times with the copied CoronaBuilder:
   - Android, with no certificate: CoronaBuilder signs with the engine's debug keystore, and writes an APK and an AAB;
   - iOS for the simulator, with no certificate: CoronaBuilder signs the app ad hoc. This is the only iOS package
     CoronaBuilder makes with no signing identity, so the device templates are not packaged here;
   - a web app, with the engine's own `Corona Simulator.app/Contents/Resources/webtemplate.zip`.
5. Checks each package:
   - the APK has a `classes*.dex`, `AndroidManifest.xml`, `assets/resource.car`, and, for each of `arm64-v8a`,
     `armeabi-v7a`, `x86` and `x86_64`, every native library `Corona.aar` has for any of them, each a complete ELF file;
   - the app has an `Info.plist`; its `CFBundleExecutable` exists and is a Mach-O file built for `arm64` and `x86_64`
     (`lipo -archs`); `resource.corona-archive` exists; `codesign -v` passes;
   - the web app's folder has `index.html`, `index-debug.html`, `index-nosplash.html`, `Smoke.data` and `Smoke.bin`;
     in `Smoke.bin`, `Smoke.wasm` starts with the WebAssembly mark (`\0asm`), and `Smoke.js` names `/resource.car`
     in the `loadPackage` call, holds no `CORONA_…PLACEHOLDER` left from the template, and still defines
     `loadPackage` with its parameter. A packager that matches the definition instead of the call writes the file
     list there, and the page stops on a syntax error.
6. Opens the web app's debug page in a browser when `--browser` is given (see below). Without it, it prints that the
   page was not opened; that line is never an `ok`.

Four options, all off by default:

- `--expect-java <version>` also checks the Java bundled in `Corona Simulator.app` (`Contents/jre/jdk/Contents/Home`):
  its `release` file names that version (`JAVA_VERSION`, such as `21.0.13.1`, or `JAVA_RUNTIME_VERSION` up to its
  first `-`, such as `21.0.13.1+2`); `bin/java` and `bin/jlink` hold `arm64` and `x86_64`; there is no CDS archive
  (`.jsa`); and `jlink --version` prints exactly one line on stdout under each architecture this Mac can run. The
  Android Gradle Plugin reads all of that output as a version, and a CDS archive built for the other architecture
  adds a warning line to it. The `smoke` job passes the version of the Temurin rows in `.github/pins/downloads.txt`.
- `--keep <dir>` copies the packages out into `<dir>` (new or empty): `android/Smoke.apk`, `android/Smoke.aab`,
  `ios/Smoke.app` and `html5/Smoke.html5`, whatever was made, also when a check fails.
- `--project <dir>` packages `<dir>` instead of `project/`. Its plugins come from the plugin archives in
  `~/Solar2DPlugins` when that folder exists (the temporary home links to it); a plugin that is not there is fetched
  as in any build.
- `--browser <program>` also opens the web app in that Chrome: it serves the app's folder on `127.0.0.1` (a free
  port), starts the program with a new profile in the temporary dir and `--headless=new --mute-audio
  --disable-background-networking --disable-component-update --no-first-run --disable-sync --use-mock-keychain`,
  talks to it over `--remote-debugging-pipe`, opens `index-debug.html` and waits up to 60 seconds for the line
  `project/main.lua` prints. The check line names Chrome's version, and the first uncaught exception when the line
  does not come. Chrome is ended by the process id it was started with. It cannot go with `--project`, whose page
  prints something else. The `smoke` job passes the runner's Chrome.

It prints one `smoke-build: ok:` or `smoke-build: FAIL:` line per check. When CoronaBuilder exits non-zero, it prints
the end of its output. The temporary dir is removed at the end, also on failure, and nothing is written into the
checkout.

Exit codes:

- 0: every package was made and every check passed;
- 1: a check failed, the failed checks are named on the last line;
- 2: it could not check: no JDK or Android SDK, a DMG that does not mount, no engine layout in the dir, an empty
  `--expect-java`, a `--keep` dir that is not empty, a `--project` dir that does not exist, a `--browser` that is not
  a program, `--browser` with `--project`.

## What it needs

- `JAVA_HOME`: a JDK. The script requires it, but CoronaBuilder uses the Java bundled in `Corona Simulator.app` when
  there is one.
- `ANDROID_HOME`: an Android SDK. CoronaBuilder's Android setup writes the engine's licence file into
  `$ANDROID_HOME/licenses/`.
- `GRADLE_USER_HOME` is passed through, and defaults to `~/.gradle` (the temporary home would otherwise give every run
  an empty Gradle cache). On a machine with no Gradle cache, the Android package downloads Gradle and its libraries;
  a failed download fails the smoke.
- An Xcode, picked as usual by `DEVELOPER_DIR` or `xcode-select`, whose iphoneos SDK the engine's templates list.
- For `--browser`, a Chrome that runs headless; the page needs nothing outside `127.0.0.1`.

## Running it by hand

From the repository root:

```sh
JAVA_HOME=<a JDK> ANDROID_HOME=<an Android SDK> python3 .github/scripts/smoke-build.py run Corona-<year>.<build>.dmg
JAVA_HOME=<a JDK> ANDROID_HOME=<an Android SDK> python3 .github/scripts/smoke-build.py run <dir with Corona Simulator.app and Native>
JAVA_HOME=<a JDK> ANDROID_HOME=<an Android SDK> python3 .github/scripts/smoke-build.py run --expect-java 21.0.13.1 --keep <new dir> <dmg or dir>
JAVA_HOME=<a JDK> ANDROID_HOME=<an Android SDK> python3 .github/scripts/smoke-build.py run --browser "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" <dmg or dir>

# the script's own test
JAVA_HOME=<a JDK> ANDROID_HOME=<an Android SDK> python3 .github/scripts/smoke-build.py selftest [--expect-java <version>] <dmg or dir>
```

`selftest` copies the engine layout and runs the smoke on copies of it: the unbroken copy must pass, a copy whose iOS
simulator template has no executable must fail the executable check, a copy whose `Corona.aar` has no `libcorona.so`
must fail the `libcorona.so` check, a copy whose `Corona.aar` has nothing for `arm64-v8a` must fail that ABI's
checks, and a copy whose `webtemplate.zip` has an object in place of the `loadPackage` definition's parameter must
fail the `loadPackage` check. A dir with no engine layout must be reported as not checkable. With `--expect-java`, the
unbroken copy must also pass the Java check, and that check alone must fail on copies whose Java has another version in
`release`, a `bin/java` with only `arm64`, a `.jsa` file, no `bin/jlink`, or a `bin/jlink` that prints a warning line
before the version. It exits 0 when every expectation holds. It packages fifteen times, so it takes a few minutes. It
does not open a browser.

## Comparing packages

`package-diff.py <old> <new>` compares two APKs, or two AABs, and lists every difference that is not allowed:

- an entry in one package only;
- an entry whose bytes differ (assets, resources, native libraries and every other file);
- a manifest (`AndroidManifest.xml`, or `<module>/manifest/AndroidManifest.xml` in an AAB) or resource table
  (`resources.arsc`, or `<module>/resources.pb`) that differs once decoded by `aapt2 dump xmltree` or
  `aapt2 dump resources`;
- a DEX file whose list of classes, or of the methods those classes define, differs.

Allowed, and never listed: `BUNDLE-METADATA/**`, `BundleConfig.pb`, the JAR signature files (`META-INF/MANIFEST.MF`,
`META-INF/*.SF`, `*.RSA`, `*.DSA`, `*.EC`), and DEX files whose bytes differ while their lists are equal. The APK
signing block is not a zip entry, so it is never compared.

It needs `ANDROID_HOME`, and takes `aapt2` from its newest `build-tools`. Exit codes: 0 no difference beyond the allowed
ones; 1 differences, each on its own `package-diff:` line; 2 it could not check (not a readable zip, no `aapt2`, an
entry `aapt2` cannot decode, a DEX file it cannot read).

`package-diff.py selftest <apk or aab>` plants changes in copies of a package and checks that a copy of itself
passes; a changed asset, a changed native library, an added and a removed entry, a DEX with one class fewer, a changed
manifest and a changed resource table are each listed; changed signature files, a new `BUNDLE-METADATA` entry and DEX
bytes with equal lists pass; and a truncated copy cannot be checked.
