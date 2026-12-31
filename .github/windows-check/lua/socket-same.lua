-- LuaSocket: answers that 3.0-rc1 and 3.1.0 must both give, on the same system. Only 127.0.0.1 and ::1.
local here = (debug.getinfo(1, "S").source:match("^@(.*[/\\])")) or ""
local case = dofile(here .. "common.lua")
local check, results = case.check, case.results

local socket = require("socket")
local http = require("socket.http")
local url = require("socket.url")
local mime = require("mime")
local ltn12 = require("ltn12")
local HOST, WAIT = "127.0.0.1", 5

local function pair()
	local server = assert(socket.bind(HOST, 0))
	server:settimeout(WAIT)
	local _, port = server:getsockname()
	local client = assert(socket.connect(HOST, port))
	local peer = assert(server:accept())
	client:settimeout(WAIT)
	peer:settimeout(WAIT)
	return client, peer, server, port
end

local function near(seconds, wanted)
	return seconds >= wanted - 0.03 and seconds < wanted + 1
end

-- modules
check("core", require("socket.core") == socket)
for _, name in ipairs({ "socket.ftp", "socket.smtp", "socket.tp", "socket.headers", "socket.mbox", "mime.core" }) do
	local ok, module = pcall(require, name)
	check("require." .. name, ok and type(module))
end
check("setsize", type(socket._SETSIZE))
check("socketinvalid", socket._SOCKETINVALID)

-- time
local start = socket.gettime()
check("gettime", math.abs(start - os.time()) <= 2)
check("gettime.fraction", type(start))
results("sleep", socket.sleep(0.1))
check("sleep.time", near(socket.gettime() - start, 0.1))
check("sleep.negative", (pcall(socket.sleep, -1)))

-- tcp
local client, peer, server, port = pair()
check("tcp.server", tostring(server):match("^[^:]+"))
check("tcp.client", tostring(client):match("^[^:]+"))
check("tcp.fd", type(client:getfd()))
check("tcp.dirty", client:dirty())
local host, number, family = server:getsockname()
results("tcp.sockname", host, type(number), family)
host, number, family = client:getpeername()
results("tcp.peername", host, type(number), number == tonumber(port), family)
results("tcp.send", client:send("line 1\r\nline 2\nabcdef"))
results("tcp.line", peer:receive())
results("tcp.prefix", peer:receive("*l", "> "))
results("tcp.number", peer:receive(4))
peer:settimeout(0.1)
start = socket.gettime()
results("tcp.timeout", peer:receive(5))
check("tcp.timeout.time", near(socket.gettime() - start, 0.1))
peer:settimeout(0)
start = socket.gettime()
results("tcp.timeout.zero", peer:receive(1))
check("tcp.timeout.zero.time", socket.gettime() - start < 0.05)
peer:settimeout(0.1, "t")
results("tcp.timeout.total", peer:receive(1))
results("tcp.settimeout", peer:settimeout(WAIT))
results("tcp.badPattern", (pcall(peer.receive, peer, "x")))
results("tcp.range", client:send("0123456789", 3, 6))
results("tcp.fromEnd", client:send("0123456789", -2))
results("tcp.empty", client:send(""))
results("tcp.shutdown", client:shutdown("send"))
results("tcp.all", peer:receive("*a"))
results("tcp.closed", peer:receive())
results("tcp.receive.zero", client:receive(0))
local received, sent, age = client:getstats()
results("tcp.stats", received, sent, type(age))
results("tcp.close", client:close())
results("tcp.closeTwice", client:close())
results("tcp.sendClosed", client:send("x"))
peer:close()
server:settimeout(0.1)
start = socket.gettime()
results("tcp.accept.timeout", server:accept())
check("tcp.accept.time", near(socket.gettime() - start, 0.1))
server:close()
start = socket.gettime()
results("tcp.refused", socket.connect(HOST, port))
local fresh = socket.tcp()
fresh:settimeout(WAIT)
results("tcp.refused.object", fresh:connect(HOST, port))
fresh:close()

-- much data, with a peer that reads late
client, peer, server = pair()
local block, total, taken = ("0123456789abcdef"):rep(4096), 0, 0
local full
client:settimeout(0)
for _ = 1, 200 do
	local last, why, partial = client:send(block)
	total = total + (last or partial)
	if not last then
		full = why
		break
	end
end
check("tcp.full", full == nil or full == "timeout")
client:shutdown("send")
while true do
	local data, why, partial = peer:receive(65536)
	taken = taken + #(data or partial)
	if not data then
		results("tcp.much.end", why)
		break
	end
end
check("tcp.much", taken == total and total > 65536)
client:close()
peer:close()
server:close()

-- a peer that goes away without reading
client, peer, server = pair()
client:send("unread")
socket.select({ peer }, nil, WAIT)
peer:setoption("linger", { on = true, timeout = 0 })
peer:close()
results("tcp.reset", client:receive())
client:close()
server:close()

-- options
client, peer, server = pair()
for _, name in ipairs({ "keepalive", "tcp-nodelay" }) do
	results("option." .. name, client:setoption(name, true))
	results("option." .. name .. ".get", client:getoption(name))
	client:setoption(name, false)
	results("option." .. name .. ".off", client:getoption(name))
end
results("option.linger", client:setoption("linger", { on = true, timeout = 3 }))
local linger = client:getoption("linger")
results("option.linger.get", type(linger), linger.on, linger.timeout)
check("option.reuseaddr", type(server:getoption("reuseaddr")))
check("option.unknown", (pcall(client.setoption, client, "nope", true)))
client:close()
peer:close()
server:close()

-- udp
local receiver = assert(socket.udp())
receiver:settimeout(WAIT)
results("udp.bind", receiver:setsockname(HOST, 0))
_, port = receiver:getsockname()
local sender = assert(socket.udp4 and socket.udp4() or socket.udp())
results("udp.sender.bind", sender:setsockname(HOST, 0))
local _, senderPort = sender:getsockname()
results("udp.sendto", sender:sendto("second", HOST, port))
local data, from, fromPort = receiver:receivefrom()
results("udp.receivefrom", data, from, tonumber(fromPort) == tonumber(senderPort))
results("udp.sendto.empty", sender:sendto("", HOST, port))
results("udp.receive.empty", receiver:receive())
results("udp.sendto.8000", sender:sendto(("x"):rep(8000), HOST, port))
check("udp.receive.8000", #receiver:receive())
sender:sendto("0123456789", HOST, port)
-- Windows gives the part that fits as an error or as the answer: the same in both versions.
results("udp.cut", receiver:receive(4))
results("udp.setpeername", sender:setpeername(HOST, port))
results("udp.send", sender:send("connected"))
results("udp.connected.receive", receiver:receive())
results("udp.sendto.connected", (pcall(sender.sendto, sender, "x", HOST, port)))
results("udp.setpeername.none", sender:setpeername("*"))
receiver:settimeout(0.1)
start = socket.gettime()
results("udp.timeout", receiver:receive())
check("udp.timeout.time", near(socket.gettime() - start, 0.1))
receiver:close()
results("udp.option.broadcast", sender:setoption("broadcast", true))
sender:close()

-- names and addresses
check("dns.toip", (socket.dns.toip("localhost")))
check("dns.gethostname", type(socket.dns.gethostname()))
results("dns.getaddrinfo", socket.dns.getaddrinfo(HOST)[1].family, socket.dns.getaddrinfo(HOST)[1].addr)
results("dns.getaddrinfo.6", socket.dns.getaddrinfo("::1")[1].family, socket.dns.getaddrinfo("::1")[1].addr)
-- Not a name that can exist. The words come from the system.
local missing, why = socket.dns.toip("no such name")
results("dns.missing", missing, type(why))
check("dns.missing.ascii", why)
missing, why = socket.dns.getaddrinfo("no such name")
results("getaddrinfo.missing", missing, why)
missing, why = socket.connect("no such name", 80)
results("connect.missing", missing, why)

-- IPv6 on this machine
local server6 = socket.tcp6 and socket.tcp6()
if server6 and server6:bind("::1", 0) then
	server6:listen()
	local _, port6, family6 = server6:getsockname()
	results("tcp6", family6, (socket.connect6("::1", port6)) ~= nil)
	server6:close()
else
	results("tcp6", "none")
end
-- Addresses the library reads by itself (inet_pton).
local udp6 = socket.udp6 and socket.udp6()
if udp6 then
	for _, address in ipairs({ "ff02::1", "ff02::1%1", "bad", "1.2.3" }) do
		results("membership6." .. address, pcall(udp6.setoption, udp6, "ipv6-add-membership", { multiaddr = address, interface = 0 }))
	end
	udp6:close()
end
local udp4 = socket.udp4 and socket.udp4() or socket.udp()
for _, address in ipairs({ "bad", "1.2.3.4.5" }) do
	results("membership4." .. address, pcall(udp4.setoption, udp4, "ip-add-membership", { multiaddr = address, interface = "*" }))
end
udp4:close()

-- select
client, peer, server = pair()
local readable, writable, message = socket.select({ peer }, nil, 0)
results("select.idle", #readable, #writable, message)
start = socket.gettime()
socket.select({ peer }, nil, 0.1)
check("select.time", near(socket.gettime() - start, 0.1))
readable, writable, message = socket.select(nil, { client }, WAIT)
results("select.write", #readable, #writable, message, writable[client])
client:send("x")
readable = socket.select({ peer, server }, nil, WAIT)
results("select.read", #readable, readable[peer])
results("select.nothing", #socket.select(nil, nil, 0.01))
-- More sockets than one select can take on Windows (64) is a Lua error there.
local many = {}
for i = 1, 65 do many[i] = assert(socket.udp4()) end
if case.windows then
	check("select.65", (pcall(socket.select, many, nil, 0)))
end
for i = 1, 65 do many[i]:close() end
client:close()
peer:close()
server:close()

-- exceptions
results("try", socket.try(1, 2))
results("protect", socket.protect(function() socket.try(nil, "reason") end)())
results("protect.error", pcall(socket.protect(function() error("plain", 0) end)))
results("skip", socket.skip(1, "a", "b", "c"))

-- http against a server in this file: the client's socket answers itself when it is first read
local function request(options, reply)
	local listener = assert(socket.bind(HOST, 0))
	listener:settimeout(WAIT)
	local _, listenPort = listener:getsockname()
	local lines, body = {}, {}
	options.url = "http://" .. HOST .. ":" .. listenPort .. options.path
	options.path = nil
	options.sink = ltn12.sink.table(body)
	options.create = function()
		local inner, served = assert(socket.tcp()), false
		local wrapper = {}
		for _, name in ipairs({ "settimeout", "connect", "send", "close" }) do
			wrapper[name] = function(_, ...) return inner[name](inner, ...) end
		end
		function wrapper:receive(...)
			if not served then
				served = true
				local connection = assert(listener:accept())
				connection:settimeout(WAIT)
				repeat
					local line = assert(connection:receive())
					if not line:lower():find("^user%-agent") then
						lines[#lines + 1] = line:gsub(listenPort, "PORT")
					end
				until line == ""
				connection:send(reply)
				connection:close()
			end
			return inner:receive(...)
		end
		return wrapper
	end
	local result, code, _, status = http.request(options)
	listener:close()
	table.sort(lines)
	return result, code, status, table.concat(body), table.concat(lines, ";")
end
results("http.get", request({ path = "/a/b?c=d&e" }, "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nbody"))
results("http.chunked", request({ path = "/" },
	"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n"))
results("http.close", request({ path = "/old" }, "HTTP/1.0 200 OK\r\n\r\nto the end"))
results("http.404", request({ path = "/no" }, "HTTP/1.1 404 Not Found\r\nContent-Length: 2\r\n\r\nno"))
results("http.refused", http.request("http://" .. HOST .. ":" .. port .. "/"))

-- url, mime, ltn12
local parts = url.parse("http://user:secret@example.com:8080/a/b;c?d=e#f")
results("url.parse", parts.scheme, parts.user, parts.password, parts.host, parts.port, parts.path, parts.params, parts.query,
	parts.fragment)
check("url.build", url.build(parts))
check("url.escape", (url.escape("a b/c+\195\169~")))
check("url.unescape", (url.unescape("a%20b%2Fc%c3%a9")))
for i, relative in ipairs({ "g", "./g", "/g", "?y", "#s", "..", "../../../g", "//example.org/z" }) do
	check("url.absolute." .. i, url.absolute("http://example.com/a/b/c?d", relative))
end
local bytes = {}
for i = 0, 255 do bytes[#bytes + 1] = string.char(i) end
bytes = table.concat(bytes)
check("mime.b64.all", mime.unb64((mime.b64(bytes))) == bytes)
results("mime.b64", mime.b64("abcd"))
results("mime.unb64", mime.unb64("YWJj\nZA=="))
results("mime.qp", mime.qp("a=\195\169 b"))
results("mime.wrp", mime.wrp(4, "abcdefgh", 4))
results("mime.eol", mime.eol(0, "a\nb\r\nc"))
results("mime.dot", mime.dot(2, ".a\r\n.b"))
local out = {}
results("ltn12.pump", ltn12.pump.all(ltn12.source.chain(ltn12.source.string(("text "):rep(30)), mime.encode("base64")),
	ltn12.sink.chain(mime.wrap("base64", 40), (ltn12.sink.table(out)))))
check("ltn12.wrapped", table.concat(out))

-- finalizers: more sockets than a process may keep open
for i = 1, 600 do
	assert(socket.tcp())
	if i % 50 == 0 then collectgarbage() end
end
check("gc.600", true)
case.done()
