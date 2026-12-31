# Pins

The files the release build (`.github/workflows/build.yml`) downloads by address are pinned: each is checked against a
hash committed here before anything uses it, the libraries of the engine's own Android build too, and each action is
named by its full commit SHA. A file that changes at its address fails the job instead of reaching a release. What the
build fetches without a hash of ours is listed under "Not pinned".

Files:

- `downloads.txt`: the manifest, one row per pinned item.
- `../scripts/fetch-pinned.sh`: the helper that downloads a `file` row and checks it.
- `../scripts/setup-emscripten.sh`: installs the HTML5 build's compiler from three `file` rows.

## The manifest

One row per line, six fields separated by spaces:

```
name kind algorithm hash url version
```

- `name`: unique in the file. The helper and the workflow steps refer to a row by it.
- `kind`:
  - `file`: the helper downloads it. `algorithm` is `sha256` or `sha512`, `hash` is hex, `url` is where it comes from.
  - `record`: the helper never downloads it. The row only records a value that another file must agree with: a version
    alone (`-` in the fields it does not use), or the hash and address of a file another tool downloads and checks
    itself.
- `version`: the publisher's version of the file, for people and checks to read.

Lines that start with `#` and blank lines are skipped; Windows line ends are read too.

The `record` rows are the Android build's toolchain: the Gradle distribution (the wrapper downloads it and checks it
against `distributionSha256Sum` in `platform/android/gradle/wrapper/gradle-wrapper.properties`), the committed wrapper
jar, and the Android Gradle Plugin version in `platform/android/build.gradle.kts`. Those files must agree with the rows.

## The helper

```
.github/scripts/fetch-pinned.sh <name> <destination>
.github/scripts/fetch-pinned.sh selftest
```

It downloads the row's `url` with `curl -fL` and retries to a temporary file beside `<destination>`, checks its hash
(`sha256sum`/`sha512sum`, else `shasum -a`), and only then moves it onto `<destination>`. On any failure the temporary
file is removed and `<destination>` is left as it was. Two runs at once each use their own temporary file.

Exit codes:

- 0: the file is in place and matched its hash;
- 1: the hash did not match; `expected` and `actual` are printed;
- 2: it could not fetch: bad usage, a name missing from the manifest or listed twice (named), a `record` row, a
  malformed row, no hash tool, no destination folder;
- 3: the download failed (an HTTP error, no network, an incomplete transfer).

`selftest` runs every case above against a scratch manifest of `file://` addresses, with no network, and checks that
every row of `downloads.txt` is well formed and named once. `PINS_MANIFEST` points the helper at another manifest.

## The Emscripten toolchain

```
.github/scripts/setup-emscripten.sh <folder>
.github/scripts/setup-emscripten.sh selftest
```

It fetches the rows `emscripten-mac-arm64`, `emscripten-node-mac-arm64` and `emscripten-python-mac-arm64` with the
helper, unpacks them into `<folder>/toolchain`, `<folder>/node` and `<folder>/python`, writes the compiler's config
file, and prints the path of `<folder>/env.sh`. Source that file to put `emcc`, `node` and `python3` first in the `PATH`:

```
. "$(.github/scripts/setup-emscripten.sh "$HOME/emscripten")"
```

It needs nothing else: no emsdk script, npm or pip (the toolchain archive carries the JavaScript packages the compiler
runs on). `<folder>` must be empty or missing; `env.sh` is written only when everything else is in place. The rows are
builds for macOS on arm64. Exit codes are the helper's, with 2 also for an archive that does not unpack into one top
folder holding the expected program. `selftest` runs on small archives with no network. `toolchain-check.py` checks that
each row it names is a `file` row.

## Bumping a pin

1. Download the new file once and compare it with the checksum its publisher gives. Where there is none, say so in the
   comment above the row.
2. Write its hash (`shasum -a 256 <file>`), address and version in the row. Keep the name unless the file's purpose
   changes, so the workflow steps need no edit.
3. Run `.github/scripts/fetch-pinned.sh selftest`, and fetch the row once with the helper to see it pass.

Gradle is bumped in `platform/android`: take the `-all` checksum from gradle.org's release checksums page, then run
`./gradlew wrapper --gradle-version <v> --distribution-type all --gradle-distribution-sha256-sum <sum>` twice (the
second run writes the new version's own jar and scripts). Check the jar against the page's wrapper checksum and write
both hashes in the `record` rows. The Android Gradle Plugin row follows `build.gradle.kts`.

Emscripten is pinned at a version that still builds for the oldest browsers the HTML5 build keeps (the `MIN_*`
flags in `platform/emscripten/gmake/build_app.sh`). A newer Emscripten drops some of those browsers, so moving to one
is first a question for the maintainers: which players it leaves behind. Then bump the three rows together.

An action is bumped by its SHA: write the full commit SHA that the new tag names, with the tag in the trailing
comment.

Where some hashes come from:

- `emscripten-mac-arm64` and `emscripten-python-mac-arm64`: their publisher gives no sha256, only an MD5 in the
  storage's object metadata. Each was downloaded once, its MD5 compared with that one, and its sha256 computed.
- `emscripten-node-mac-arm64`: Node 24.7.0 as Emscripten's storage serves it. Its sha256 is the one nodejs.org lists in
  `SHASUMS256.txt` for v24.7.0, and the downloaded file matched it.
- `jre.win32.7z` and `redist.win32.7z`: no checksum is published. Each was downloaded once and its hash computed. The
  Java inside `jre.win32.7z` is JetBrains Runtime 17.0.6 (its `release` file). `redist.win32.7z` holds Microsoft's
  Visual C++ runtime DLLs.
- The two NuGet packages: nuget.org publishes SHA-512 only, in base64. The manifest holds it in hex:
  `echo <base64> | base64 -d | xxd -p -c 64`.

## Android dependency verification

`platform/android/gradle/verification-metadata.xml` turns on Gradle's dependency verification for the engine's own
Android build. It is strict: every library, Gradle plugin and their `.pom` and `.module` files must match a sha256
written there, or the build stops and names the file. `-sources.jar` and `-javadoc.jar` files are not checked.

It checks this source tree only. The app template (`exportCoronaAppTemplate` in `platform/android/app/build.gradle.kts`)
takes `gradle/wrapper/**` and not this file: plugins add their own libraries to each app, some at open versions, and a
strict file would stop those builds. For the same reason, the engine's source tree fails verification when plugins are
built inside it: their libraries are not listed. Build it with `--dependency-verification lenient`, or add them with the
steps below.

An app built from the engine's source tree (the `:App` module, see `platform/android/README.md`) is checked too, and
the libraries it needs with no plugins are listed. Not tried: an app with `android.supportsFoldables = true` in its
`build.settings`, which needs `androidx.window` 1.5.1 and its dependencies; if it stops naming missing checksums, add
them with the steps below, passing that app as `coronaSrcDir`.

Regenerate it after a library or plugin version changes, from `platform/android`, with the tasks the release build runs
and an app build. Start from an empty Gradle home: Gradle neither lists nor checks some parent files that are already in
its cache, so a file written from a filled cache can stop the first build on a new machine or runner. The app build
needs an installed Corona Native.

```
export GRADLE_USER_HOME="$(mktemp -d)"
./gradlew --write-verification-metadata sha256 clean
./gradlew --write-verification-metadata sha256 installAppTemplateAndAARToSim -PcoronaNativeOutputDir=<empty folder>
./gradlew --write-verification-metadata sha256 :App:assembleRelease -PcoronaSrcDir="$PWD/../../.github/smoke-build/project"
```

Then check the result from a second empty Gradle home, with the file in force:

```
export GRADLE_USER_HOME="$(mktemp -d)"
./gradlew clean
./gradlew installAppTemplateAndAARToSim -PcoronaNativeOutputDir=<empty folder>
./gradlew :App:assembleRelease -PcoronaSrcDir="$PWD/../../.github/smoke-build/project"
```

Gradle adds the new entries and keeps the old ones (delete those of versions no longer used by hand). Then read the
diff before committing: each new entry should be a library or version you meant to bring in. A changed hash for a
version already listed means the file changed at its origin: stop and find out why. If two repositories serve different
bytes for one file, keep both hashes (Gradle's `also-trust`) with a comment saying why.

The first run also adds libraries that only on-device tests use: `com.android.tools.utp`, `com.google.testing.platform`
and `multidex-instrumentation`. They are not listed yet, because the file was written with no network from a machine
that did not have them; no build above asks for them.

Gradle writes only the `aapt2` jar of the system it runs on. The macOS, Windows and Linux jars of `aapt2` are all
listed; after an Android Gradle Plugin bump, add the other two systems' jars of the new version by hand (`shasum -a 256`
of each, fetched once from Google's Maven repository).

## Sample code

The installers carry `coronalabs/samples-coronasdk` checked out at a fixed commit (`ref:` in the workflow), not its
newest one. The sample code in the installers changes only when someone bumps that commit.

## Not pinned

Seven installs keep no checksum of ours. Each is checked by its own installer, or not at all:

- `imagemagick` (Homebrew): draws the build number on the DMG background.
- `python-setuptools` (Homebrew): kept for npm's native module builds.
- `icu4c` (Homebrew): kept current for Homebrew's Node after the other installs. Homebrew has no real version pin for
  these three; it checks each package against the sha256 in its own formula.
- The Visual Studio MFC component: Visual Studio's own installer fetches it from Microsoft, and any check is that
  installer's.
- The .NET 8 runtime from Chocolatey, at exact version 8.0.34, which the Windows signing tool runs on: the version is
  fixed, and Chocolatey checks Microsoft's installer against the SHA-512 written in its own package.
- The Android NDK and CMake 3.22.1, two installs that the Android Gradle Plugin fetches from Google for the engine's
  native libraries: Google's installer checks them against Google's own list.

Two more fetches are not in the manifest:

- The SDL2 port of the HTML5 build, from GitHub: the pinned Emscripten fetches it and checks it against a hash of its
  own (release 2.32.10).
- The Android Gradle Plugin and the libraries that the smoke job's test app resolves: nobody checks them, because the
  app template carries no verification file. They are never shipped.

If one of these publishers were compromised, this build would not notice, except for the SDL2 port, whose hash is
inside the pinned toolchain.

Ghostscript (`gs`) is no longer installed: no script calls it. Whether ImageMagick needs it is untested until a runner
builds the DMG; to put it back, add `gs` to the `brew install imagemagick` line.

## Untested on a runner

The scripts here were run on a Mac, and the workflow steps were run outside GitHub Actions where they could be. None
of the following has run on a GitHub runner yet; each stays untested until the release workflow runs there once:

- every edit of `build.yml` and `public-text-selftest.yml`: the action SHAs, the steps that fetch through the helper,
  and the `toolchain-check.py` step of the source-code job;
- the `webtemplate` job: `setup-emscripten.sh` on the runner, the first fetch of its three rows, and the template built
  with Emscripten 5.0.7 there;
- the macOS Java step (`bundle-jdk.sh` on the runner's own `lipo`) and the DMG built with it;
- appdmg from its lockfile on the runner's Node;
- the Windows steps: `nxtemplate`, `jre.win32.7z`, `redist.win32.7z`, the NuGet packages installed from a local folder,
  the .NET runtime at 8.0.34, and each install in its own step;
- the Android jobs on the runner: Gradle 8.14.9 fetched and checked by the wrapper, dependency verification on the
  runner's first build, and the NDK and CMake that the Android Gradle Plugin fetches there;
- the smoke job with `--expect-java`, and with `--browser` and the runner's own Chrome;
- ImageMagick without Ghostscript (see above).
