# network-next

The Java sources of the `network` library for Android. The engine's Android library compiles them from here
(`platform/android/sdk/build.gradle.kts`), in place of `plugins/network/android/src`.

They started as a copy of `plugins/network/android/src` from the `plugins/network` submodule at commit
`584f49f59cba5ab7047af5e3460e1940184e43be`, with the same packages and class names: the engine loads `network.LuaLoader`
by name, and the generated `LuaHelper` calls `network.NetworkRequest`. The files keep their original headers and the
engine's MIT licence (`LICENSE.md` at the top of this repository).

`LuaHelper.java.template` and `shared/network.lua` are still read from the submodule, which is not changed.

## Upstream changes

`reviewed-upstream` holds the tree hash of the submodule's `android/src` that this folder was last compared with. The
`Plugin drift` workflow fails a pull request when the submodule's `android/src` differs from it. After reviewing an
upstream change and porting what applies, update the hash:

```sh
git -C plugins/network rev-parse HEAD:android/src > plugins/network-next/reviewed-upstream
```
