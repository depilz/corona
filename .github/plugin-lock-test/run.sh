#!/bin/sh
# Builds the engine's own Lua 5.1 (it carries os.execute2, which the plugin collector calls) and
# LuaFileSystem from external/ with cc, then runs the plugin lock cases against
# platform/resources/CoronaBuilderPluginCollector.lua. Everything it builds or writes goes into a
# temporary folder that is removed at the end.
#
# Usage: .github/plugin-lock-test/run.sh   (from anywhere; needs cc, tar and sha256sum or shasum)

set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
work=$(mktemp -d)
trap 'chmod -R u+rwx "$work"; rm -rf "$work"' EXIT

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

cd "$work"
LUA_PATH="$root/platform/resources/?.lua" LUA_CPATH="$work/?.so" \
	"$work/lua" "$root/.github/plugin-lock-test/cases.lua" "$root/platform/resources/CoronaBuilderPluginCollector.lua" "$work"
