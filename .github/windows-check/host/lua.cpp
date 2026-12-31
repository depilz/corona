// A Lua with the engine's own copies of the libraries, as the engine registers them: no window, no renderer.
//
//     check-lua.exe <script.lua> [argument...]
//
// lfs, lsqlite3, socket.core and mime.core are the compiled libraries; socket, socket.http and the other Lua files of
// LuaSocket are the byte code the engine links (luaload_luasocket_*). Exit 0, 1 on a Lua error, or os.exit's code.

#include <stdio.h>
#include <stdlib.h>
extern "C"
{
	#include "lua.h"
	#include "lualib.h"
	#include "lauxlib.h"
	int luaopen_socket_core(lua_State *L);
	int luaopen_mime_core(lua_State *L);
	int luaopen_lfs(lua_State *L);
	int luaopen_lsqlite3(lua_State *L);
}

#define LUASOCKET_FILES( X ) X(socket) X(ftp) X(headers) X(http) X(mbox) X(smtp) X(tp) X(url) X(mime) X(ltn12)

namespace Rtt
{
	#define DECLARE( name ) int luaload_luasocket_##name(lua_State *L);
	LUASOCKET_FILES( DECLARE )
}

// The loader pushes the file's chunk; calling it with require's argument gives the module.
template <int (*LOADER)(lua_State *)>
static int openFile(lua_State *L)
{
	int count = lua_gettop(L);
	LOADER(L);
	lua_insert(L, 1);
	lua_call(L, count, 1);
	return 1;
}

static const luaL_Reg kModules[] =
{
	{ "lfs", luaopen_lfs },
	{ "lsqlite3", luaopen_lsqlite3 },
	{ "socket.core", luaopen_socket_core },
	{ "mime.core", luaopen_mime_core },
	{ "socket", openFile<Rtt::luaload_luasocket_socket> },
	{ "socket.ftp", openFile<Rtt::luaload_luasocket_ftp> },
	{ "socket.headers", openFile<Rtt::luaload_luasocket_headers> },
	{ "socket.http", openFile<Rtt::luaload_luasocket_http> },
	{ "socket.mbox", openFile<Rtt::luaload_luasocket_mbox> },
	{ "socket.smtp", openFile<Rtt::luaload_luasocket_smtp> },
	{ "socket.tp", openFile<Rtt::luaload_luasocket_tp> },
	{ "socket.url", openFile<Rtt::luaload_luasocket_url> },
	{ "mime", openFile<Rtt::luaload_luasocket_mime> },
	{ "ltn12", openFile<Rtt::luaload_luasocket_ltn12> },
	{ NULL, NULL }
};

int main(int argc, char **argv)
{
	if (argc < 2)
	{
		fprintf(stderr, "usage: %s <script.lua> [argument...]\n", argv[0]);
		return 2;
	}
	lua_State *L = luaL_newstate();
	luaL_openlibs(L);
	lua_getglobal(L, "package");
	lua_getfield(L, -1, "preload");
	for (const luaL_Reg *module = kModules; module->name; module++)
	{
		lua_pushcfunction(L, module->func);
		lua_setfield(L, -2, module->name);
	}
	lua_pop(L, 2);
	int status = luaL_loadfile(L, argv[1]);
	for (int i = 2; status == 0 && i < argc; i++)
	{
		lua_pushstring(L, argv[i]);
	}
	if (status == 0)
	{
		status = lua_pcall(L, argc - 2, 0, 0);
	}
	if (status != 0)
	{
		const char *message = lua_tostring(L, -1);
		fprintf(stderr, "%s\n", message ? message : "error object is not a string");
	}
	lua_close(L);
	return status == 0 ? 0 : 1;
}
