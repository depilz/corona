# Pins

The files the release build (`.github/workflows/build.yml`) downloads by address are pinned: each is checked against a
hash committed here before anything uses it, the libraries of the engine's own Android build too, and each action is
named by its full commit SHA. A file that changes at its address fails the job instead of reaching a release. What the
build fetches without a hash of ours is listed under "Not pinned".

Files:

- `downloads.txt`: the manifest, one row per pinned item.
- `../scripts/fetch-pinned.sh`: the helper that downloads a `file` row and checks it.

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

## Bumping a pin

1. Download the new file once and compare it with the checksum its publisher gives. Where there is none, say so in the
   comment above the row.
2. Write its hash (`shasum -a 256 <file>`), address and version in the row. Keep the name unless the file's purpose
   changes, so the workflow steps need no edit.
3. Run `.github/scripts/fetch-pinned.sh selftest`, and fetch the row once with the helper to see it pass.

Gradle is bumped in `platform/android`: take the `-all` checksum from gradle.org's release checksums page, then run
`./gradlew wrapper --gradle-version <v> --distribution-type all --gradle-distribution-sha256-sum <sum>` twice (the
second run writes the new version's own jar and scripts). Check the jar against the wrapper checksum that Gradle
publishes beside the distribution (`gradle-<v>-wrapper.jar.sha256`) and write both hashes in the `record` rows. The
Android Gradle Plugin row follows `build.gradle.kts`.

An action is bumped by its SHA: write the full commit SHA that the new tag names, with the tag in the trailing
comment.

Where some hashes come from:

- `emsdk.tar.xz`: its publisher gives no checksum. The hash was computed from an older copy of the same size
  (238481477 bytes; the release file has not changed since 2021). The first fetch on a runner confirms it.
- `jre.win32.7z` and `redist.win32.7z`: no checksum is published. Each was downloaded once and its hash computed. The
  Java inside `jre.win32.7z` is JetBrains Runtime 17.0.6 (its `release` file). `redist.win32.7z` holds Microsoft's
  Visual C++ runtime DLLs.
- The two NuGet packages: nuget.org publishes SHA-512 only, in base64. The manifest holds it in hex:
  `echo <base64> | base64 -d | xxd -p -c 64`.

## Android dependency verification

`platform/android/gradle/verification-metadata.xml` turns on Gradle's dependency verification for the engine's own
Android build. It is strict: every library, Gradle plugin and their `.pom` and `.module` files must match a sha256
written there, or the build stops and names the file. `-sources.jar` and `-javadoc.jar` files are not checked.

It checks this source tree, and the smoke job's test app. The app template (`exportCoronaAppTemplate` in
`platform/android/app/build.gradle.kts`) takes `gradle/wrapper/**` and not this file: plugins add their own libraries to
each app, some at open versions, and a strict file would stop those builds. For the same reason, the engine's source
tree fails verification when plugins are built inside it: their libraries are not listed. Build it with
`--dependency-verification lenient`, or add them with the steps below.

The smoke job's test app has no plugins, so `smoke-build.py` adds this file to the app template inside its own
temporary copy of the engine (not with `--project`), and its Android pack stops on a library that is not listed or does
not match.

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

The first run also asks for four libraries that no build here needs: `com.android.tools.utp:gradle-work-action` and
`multidex-instrumentation`, which only on-device tests use, and Kotlin's `kotlin-build-tools-impl` and
`kotlin-compiler-embeddable`. They are not listed, and need not be: no build above stops without them, and the check
from a second empty home passes. Delete their entries when a run adds them.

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

The Android SDK's platform 37.0 and build-tools 36.0.0 come with the runner's image. The `native` job stops, naming
the package, when either is missing, so the Android Gradle Plugin never downloads them there.

One more fetch is not in the manifest: the SDL2 port (`version_24`, from GitHub) of the HTML5 build. The pinned
Emscripten SDK fetches it and checks it against a hash of its own.

If one of these publishers were compromised, this build would not notice, except for the SDL2 port, whose hash is
inside the pinned SDK.

Ghostscript (`gs`) is no longer installed: no script calls it. Whether ImageMagick needs it is untested until a runner
builds the DMG; to put it back, add `gs` to the `brew install imagemagick` line.

## Untested on a runner

The scripts here were run on a Mac, and the workflow steps were run outside GitHub Actions where they could be. None
of the following has run on a GitHub runner yet; each stays untested until the release workflow runs there once:

- every edit of `build.yml` and `public-text-selftest.yml`: the action SHAs, the steps that fetch through the helper,
  the `emsdk` step's new place after the source is unpacked, and the `toolchain-check.py` step of the source-code job;
- the first fetch of `emsdk.tar.xz`, which confirms its hash;
- the macOS Java step (`bundle-jdk.sh` on the runner's own `lipo`) and the DMG built with it;
- appdmg from its lockfile on the runner's Node;
- the Windows steps: `nxtemplate`, `jre.win32.7z`, `redist.win32.7z`, the NuGet packages installed from a local folder,
  the .NET runtime at 8.0.34, and each install in its own step;
- the Android jobs on the runner: Gradle 9.9.4 fetched and checked by the wrapper, dependency verification on the
  runner's first build, the native job's check for platform 37.0 and build-tools 36.0.0, and the NDK and CMake that
  the Android Gradle Plugin fetches there;
- the smoke job's Android pack checked against the verification file;
- the smoke job with `--expect-java`;
- ImageMagick without Ghostscript (see above).
