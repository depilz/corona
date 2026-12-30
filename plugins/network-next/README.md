# network-next

The engine's own copy of the `network` library's native sources, built in place of the `plugins/network` submodule's.
Each folder started as a copy of the submodule at commit `584f49f59cba5ab7047af5e3460e1940184e43be`:

- `android/src`: the Java sources for Android. The engine's Android library compiles them from here
  (`platform/android/sdk/build.gradle.kts`). They keep the same packages and class names: the engine loads
  `network.LuaLoader` by name, and the generated `LuaHelper` calls `network.NetworkRequest`.
- `apple`: the Objective-C++ sources for iOS, tvOS and macOS. The tvOS project (`platform/tvos/ratatouille.xcodeproj`)
  compiles them itself; iOS and macOS build them through the two projects below.
- `ios/NetworkPlugin.xcodeproj`: builds the static library for iOS, named by `platform/iphone/ratatouille.xcodeproj`.
- `mac/NetworkPlugin.xcodeproj`: builds `network.dylib` for macOS, named by `platform/mac/ratatouille.xcodeproj` and
  `platform/mac/CoronaBuilder.xcodeproj`.

Only the `project.pbxproj` files of the submodule's `ios` and `mac` folders are copied. They differ from the
submodule's in two ways: they read `network.lua` from the submodule, and the macOS one no longer copies its result into
the submodule's `Corona` folder.

`LuaHelper.java.template` and `shared/network.lua` are still read from the submodule, which is not changed. The files
keep their original headers and the engine's MIT licence (`LICENSE.md` at the top of this repository).

## Upstream changes

`reviewed-upstream` holds one line per folder, `<folder> <tree hash>`, for the submodule's `android/src`, `apple`, `ios`
and `mac`: the trees this folder was last compared with. For `ios` and `mac` the hash covers the whole submodule folder.
The `Plugin drift` workflow fails a pull request when one of them differs from the submodule, or when a line is missing
or malformed. After reviewing an upstream change and porting what applies, update the hashes:

```sh
for f in android/src apple ios mac; do echo "$f $(git -C plugins/network rev-parse HEAD:$f)"; done > plugins/network-next/reviewed-upstream
```
