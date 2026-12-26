#!/bin/sh
# Builds the engine's own Lua 5.1 and LuaFileSystem from external/ with cc, then runs the iOS link flag
# cases against tools/buildsys-ios/libtemplate, tools/CoronaBuilder/BuilderPluginDownloader.lua and
# platform/resources/valid_build_settings.lua. The cases stub every shell call and plugin download, so no
# Xcode or network is needed. Everything it builds or writes, the plugin folder of a private HOME included,
# goes into a temporary folder that is removed at the end.
#
# Usage: .github/ios-link-flags-test/run.sh   (from anywhere; needs cc)

set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

lua_src="$root/external/lua-5.1.3/src"
lfs_src="$root/external/luafilesystem/src/lfs.c"
if [ ! -f "$lfs_src" ]; then
	echo "missing $lfs_src: run git submodule update --init external/luafilesystem" >&2
	exit 2
fi

if [ "$(uname)" = Darwin ]; then
	lua_flags=""
	module_flags="-bundle -undefined dynamic_lookup"
else
	lua_flags="-Wl,-E -ldl"
	module_flags="-shared -fPIC"
fi

sources=""
for f in "$lua_src"/*.c; do
	case "$(basename "$f")" in
		luac.c | print.c | noparser.c | luaconf.c) ;;
		*) sources="$sources $f" ;;
	esac
done

# shellcheck disable=SC2086 # the lists are meant to split
cc -O1 -w -DLUA_USE_POSIX -DLUA_USE_DLOPEN -I"$lua_src" $sources -o "$work/lua" -lm $lua_flags
# shellcheck disable=SC2086
cc -O1 -w $module_flags -I"$lua_src" "$lfs_src" -o "$work/lfs.so"

mkdir -p "$work/home/Library"
cd "$work"
HOME="$work/home" LUA_CPATH="$work/?.so" "$work/lua" "$root/.github/ios-link-flags-test/cases.lua" \
	"$root/tools/buildsys-ios/libtemplate" "$root/platform/resources" "$work" "$root/tools/CoronaBuilder"
