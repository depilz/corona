-- LuaSocket: the answers that change from 3.0-rc1 to 3.1.0. socket-changed.<system>-<old|new>.txt hold what to expect.
local here = (debug.getinfo(1, "S").source:match("^@(.*[/\\])")) or ""
local case = dofile(here .. "common.lua")
local check, results = case.check, case.results

local socket = require("socket")
local http = require("socket.http")
local ltn12 = require("ltn12")
local HOST = "127.0.0.1"

check("version", socket._VERSION)
check("userAgent", http.USERAGENT)

-- sendto on a socket that was never bound
local receiver = assert(socket.udp())
receiver:setsockname(HOST, 0)
receiver:settimeout(1)
local _, port = receiver:getsockname()
local fresh = assert(socket.udp())
results("udp.fresh.sendto", fresh:sendto("first", HOST, port))
check("udp.fresh.arrived", (receiver:receive()))
fresh:close()
receiver:close()

-- options by name
local tcp = assert(socket.tcp4 and socket.tcp4() or socket.tcp())
for _, name in ipairs({ "tcp-keepidle", "tcp-keepcnt", "tcp-keepintvl", "recv-buffer-size", "send-buffer-size", "tcp-fastopen",
	"tcp-defer-accept" }) do
	local ok, result = pcall(tcp.getoption, tcp, name)
	results("option." .. name, ok, type(result))
end
tcp:close()

-- source.table, http.request without a url
check("ltn12.source.table", type(ltn12.source.table))
results("http.host", (pcall(http.request, { host = HOST, port = port, path = "/" })))
case.done()
