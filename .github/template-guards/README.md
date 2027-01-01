# Template guards

Checks that keep the prebuilt iOS and tvOS templates, and the apps packaged from them, within what current Apple
tools accept. There are three guards, and beside them a test of the Android packager:

| Guard | Where it runs | On a problem |
|---|---|---|
| Minimum OS | `template-guards.py check`, from both `build_templates.sh` | fails the template build |
| Obsoleted APIs | `template-guards.py check`, from both `build_templates.sh` | fails the template build |
| Launch screen | the iOS packager (`platform/resources/iPhonePackageApp.lua`) | prints a warning; packaging goes on |

Files:

- `../scripts/template-guards.py`: the checker for the two template guards.
- `policy.json`: what the checker enforces (minimum OS, denied and allowed APIs, the SDK the policy was last reviewed
  against).
- `launch-screen-test.lua`: the test of the packager's launch-screen warning.
- `live-manifest-test.lua`: the test of the two text files the Android packager puts in a Live Build on macOS.

## Minimum OS

`check` reads the built files, not the Xcode project. It fails when:

- a Mach-O executable, or a member of a static library (`libtemplate.a`), was built for a minimum OS below the
  policy's `minimumOS` (today 15.0). The value is the `minos` of each `LC_BUILD_VERSION` load command, or the
  `version` of each `LC_VERSION_MIN_*` load command on older binaries, for every architecture.
- an app's `Info.plist` has a `MinimumOSVersion` below `minimumOS`. A plist without the key passes.

## Obsoleted APIs

Apple marks some APIs obsoleted (`API_OBSOLETED`): unlike deprecated ones, they are removed from use from a given OS
on. `check` lists what each binary links and references:

- linked frameworks: the dylib load commands and the auto-link options (`-framework` entries the compiler records for
  `@import`);
- undefined symbols (`nm -u`), with Objective-C class symbols reduced to their class name.

A framework or symbol on the policy's `denylist` fails the check unless its denylist entry is also on the `allowlist`,
which needs a reason in plain words. Today:

- `AssetsLibrary` (the framework and `ALAssetsLibrary`) is denied and allowed: the image picker still links it as a
  fallback that only runs when the Photos framework is missing. Remove the allowlist entry when the image provider
  moves to PHPicker.
- `UIAccelerometer` is denied with no allowlist entry: the engine only mentions it in comments.

`check` prints an `allowed:` line for each allowlist entry it used, so an allowed API stays visible in every build log.

## Launch screen

iOS apps need a launch storyboard. When an app's `build.settings` has no `iphone.plist.UILaunchStoryboardName`, the
iOS packager prints:

```
WARNING: iOS builds require a launch storyboard (UILaunchStoryboardName); set <section>.plist.UILaunchStoryboardName in build.settings, UILaunchImages alone is not enough
```

It warns whether or not `UILaunchImages` is set, and it never stops packaging. The tvOS packager has no such warning.

## When the template guards run

Both `platform/iphone/build_templates.sh` and `platform/tvos/build_templates.sh` run `check` on the built templates
after the device and simulator builds and before packing them. The build stops on any exit other than 0:

- 0: every guard passed;
- 1: a guard found a violation, printed as a `template-guards: violation:` line;
- 2: the checker could not check (a missing tool, an unreadable file, a bad policy, an empty dir). A guard that cannot
  run fails the build too.

The tools run through `xcrun`, so `DEVELOPER_DIR` picks the Xcode, as it does for the build.

## Running them by hand

From the repository root, with Python 3 and an Xcode:

```sh
# check a built template dir (every Mach-O file, static library and .app Info.plist under it)
python3 .github/scripts/template-guards.py check platform/iphone/template --platform ios
python3 .github/scripts/template-guards.py check <tvOS template dir> --platform tvos

# another policy file
python3 .github/scripts/template-guards.py check <dir> --platform ios --policy <file>

# the checker's own tests
python3 .github/scripts/template-guards.py selftest
DEVELOPER_DIR=<path to another Xcode>/Contents/Developer python3 .github/scripts/template-guards.py selftest
```

`selftest` builds small binaries with the active Xcode's `clang` in a temporary dir and checks that each guard passes
or fails them as it should: a static library member built for iOS 14.0 and an `Info.plist` with
`MinimumOSVersion` 14.0 fail, a reference to `UIAccelerometer` fails, AssetsLibrary passes through the allowlist and
fails without it, a clean template passes (symlinks and a symlink loop included), the newer-SDK notice never changes
the result, and an empty dir, an unreadable file, a missing `xcrun` or a bad policy exit 2. No binary is kept in the
repository. Run it under each Xcode the templates are built with.

The launch-screen test needs only Lua, and runs from any directory:

```sh
lua .github/template-guards/launch-screen-test.lua
```

It loads the real iOS packager with its modules stubbed and no command run, and checks four cases: `UILaunchImages`
alone and neither key warn, `UILaunchStoryboardName` alone and both keys do not, and packaging goes on in all four.
It exits 0 when every case passes.

The Live Build manifest test needs a Mac and the repository's own Lua, and runs from any directory:

```sh
bin/mac/lua .github/template-guards/live-manifest-test.lua
```

It loads the real `platform/android/create_build_properties.lua`, builds small projects with fixed file times in a
temporary folder, and compares the whole list of files with what Apache Ant 1.8.1 gives for the same projects: names
and order, times, links, default and user excludes, and what happens when a file cannot be read or written. A case
marked `differs` says where the two are meant to differ. It exits 0 when every case passes. No workflow runs it.

## Reviewing the policy for a new SDK

`policy.json` records in `reviewedSdk` the SDK version it was last reviewed against, and in `reviewedHeaders` the
headers with obsoleted APIs that were looked at then. When the active SDK is newer than `reviewedSdk`, `check` prints a
notice listing the headers of the template's linked frameworks that mark something obsoleted and are not in
`reviewedHeaders`. The notice never fails the build: it says the review is due.

To review for a new SDK:

1. Build the templates with the new Xcode and read the `template-guards: notice:` line. Each header it lists marks
   something obsoleted in a framework the template links.
2. For each listed header, look at what it marks obsoleted, and whether the engine uses it (search the source for the
   class or function names).
   - Not used: add the header to `reviewedHeaders`.
   - Used: add the framework or symbols to the `denylist` and the header to `reviewedHeaders`. Then either change the
     engine so it no longer uses them, or, if the use is a dead or legacy path that is going away, add an `allowlist`
     entry with a plain reason saying when it goes.
3. Frameworks the template does not link are not in the notice. Searching the SDK's headers for `API_OBSOLETED` finds
   the rest, if a change is about to link a new framework.
4. Raise `minimumOS` when the oldest supported OS goes up. The Xcode project's deployment target sets what the
   templates are built for; `minimumOS` is the floor they must not fall below.
5. Set `reviewedSdk` to the new SDK version. Run `selftest` under the new Xcode, and `check` on the new templates; both
   should exit 0 with no notice.
