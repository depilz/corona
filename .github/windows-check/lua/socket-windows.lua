-- LuaSocket: the answers that come from the system's own network library, so the ones a change of LuaSocket or of its
-- Windows file (wsocket.c) can move: resolver results and error texts, bind, connect, UDP, options, mime. Loopback and
-- names reserved for tests only; no traffic leaves the machine except the resolver's question for one ".invalid" name.
local suite = require("harness")
local socket = require("socket")
local mime = require("mime")

local LOOPBACK = "127.0.0.1"
local TIMEOUT = 5

local function describe(value)
	local kind = type(value)
	if kind == "table" or kind == "userdata" or kind == "function" then
		return kind
	end
	return value
end

local function results(name, ...)
	suite.check(name .. ".count", select("#", ...))
	for i = 1, select("#", ...) do
		suite.check(name .. "." .. i, describe((select(i, ...))))
	end
end

local function checkResolver()
	local dns = socket.dns
	results("dns.toip.address", dns.toip(LOOPBACK))
	results("dns.toip.localhost.first", (dns.toip("localhost")))
	-- What a person sees when the network or the name is wrong.
	results("dns.toip.unknown", dns.toip("nothing.invalid"))
	results("dns.toip.empty.returned", (pcall(dns.toip, "")))
	results("dns.toip.badName", dns.toip("not a name"))
	results("dns.tohostname.unknown.returned", (pcall(dns.tohostname, "203.0.113.1")))
	if dns.getaddrinfo then
		local list, err = dns.getaddrinfo(LOOPBACK)
		suite.check("dns.getaddrinfo.address", list and list[1].addr or err)
		suite.check("dns.getaddrinfo.family", list and list[1].family)
		results("dns.getaddrinfo.unknown", dns.getaddrinfo("nothing.invalid"))
		results("dns.getaddrinfo.badName", dns.getaddrinfo("not a name"))
		local localhost = dns.getaddrinfo("localhost")
		local families = {}
		for _, entry in ipairs(localhost or {}) do
			families[entry.family .. " " .. entry.addr] = true
		end
		suite.check("dns.getaddrinfo.localhost.inet", families["inet " .. LOOPBACK])
	end
	suite.check("dns.gethostname.type", type(dns.gethostname()))
	results("connect.unknown", socket.connect("nothing.invalid", 80))
	results("connect.badName", socket.connect("not a name", 80))
	results("tcp.connect.unknown", socket.tcp():connect("nothing.invalid", 80))
	results("bind.unknown", socket.bind("nothing.invalid", 0))
	results("udp.sendto.unknown", socket.udp():sendto("x", "nothing.invalid", 9))
end

local function checkBind()
	local server = assert(socket.bind(LOOPBACK, 0))
	local _, port = server:getsockname()
	local second = socket.tcp()
	-- Without reuseaddr: another socket on a port in use.
	results("bind.inUse", second:bind(LOOPBACK, port))
	second:close()
	-- An address of a documentation network: no machine has it.
	results("bind.notMine", socket.tcp():bind("203.0.113.1", 0))
	results("bind.badPort", pcall(socket.bind, LOOPBACK, "port"))
	local any = assert(socket.bind("*", 0))
	suite.check("bind.any.host", (any:getsockname()))
	any:close()
	local client = assert(socket.connect(LOOPBACK, port))
	local peer = assert(server:accept())
	results("connect.twice", client:connect(LOOPBACK, port))
	results("listen.connected", pcall(client.listen, client))
	client:close()
	peer:settimeout(TIMEOUT)
	results("receive.closed", peer:receive())
	peer:close()
	server:close()

	local fresh = socket.tcp()
	results("unconnected.getpeername", fresh:getpeername())
	results("unconnected.getsockname.returned", (pcall(fresh.getsockname, fresh)))
	results("unconnected.send", pcall(fresh.send, fresh, "x"))
	fresh:settimeout(0)
	-- A connection that cannot be finished at once: "timeout", and select says when it is ready.
	local listener = assert(socket.bind(LOOPBACK, 0))
	local _, listenerPort = listener:getsockname()
	local connected, err = fresh:connect(LOOPBACK, listenerPort)
	suite.check("connect.nonBlocking", connected == 1 or err == "timeout" or err)
	local _, ready = socket.select(nil, { fresh }, TIMEOUT)
	suite.check("connect.nonBlocking.ready", ready[1] == fresh)
	fresh:close()
	listener:close()
	results("connect.closedPort", socket.connect(LOOPBACK, listenerPort))
end

local function checkLargeTransfer()
	local server = assert(socket.bind(LOOPBACK, 0))
	local _, port = server:getsockname()
	local client = assert(socket.connect(LOOPBACK, port))
	local peer = assert(server:accept())
	client:settimeout(0)
	peer:settimeout(0)
	-- More than the system's buffers hold, both ends in one program: partial sends and receives must add up.
	local data = ("0123456789abcdef"):rep(256 * 1024)
	local sent, parts, length = 0, {}, 0
	local deadline = socket.gettime() + 30
	while length < #data and socket.gettime() < deadline do
		if sent < #data then
			local last, _, partial = client:send(data, sent + 1)
			sent = last or partial or sent
		end
		local all, _, partial = peer:receive(65536)
		local part = all or partial
		if part and #part > 0 then
			parts[#parts + 1] = part
			length = length + #part
		end
	end
	suite.check("large.sent", sent)
	suite.check("large.equal", table.concat(parts) == data)
	client:close()
	peer:close()
	server:close()
end

local function checkUdp()
	local receiver, sender = assert(socket.udp()), assert(socket.udp())
	results("udp.setsockname", receiver:setsockname(LOOPBACK, 0))
	receiver:settimeout(TIMEOUT)
	-- 3.0-rc1 cannot send from a socket without an address of its own; socket-changed.lua asks for that alone.
	assert(sender:setsockname(LOOPBACK, 0))
	local _, port = receiver:getsockname()
	results("udp.sendto", sender:sendto("", LOOPBACK, port))
	local data, host = receiver:receivefrom()
	suite.check("udp.empty.data", data)
	suite.check("udp.empty.host", host)
	sender:sendto(("x"):rep(8000), LOOPBACK, port)
	suite.check("udp.8000", #(receiver:receive() or ""))
	sender:sendto("0123456789", LOOPBACK, port)
	-- A buffer shorter than the packet: Windows calls that an error, other systems cut the packet.
	results("udp.cut", receiver:receive(4))
	results("udp.tooLong", sender:sendto(("x"):rep(70000), LOOPBACK, port))
	-- The answer to a packet sent to a closed port reaches the next receive as an error on Windows. LuaSocket takes that
	-- as news of the packet and goes on waiting, so the call ends as a timeout.
	local closed = assert(socket.udp())
	closed:setsockname(LOOPBACK, 0)
	local _, closedPort = closed:getsockname()
	closed:close()
	sender:setpeername(LOOPBACK, closedPort)
	sender:send("x")
	sender:settimeout(0.3)
	results("udp.closedPort", sender:receive())
	suite.check("udp.broadcast", receiver:setoption("broadcast", true))
	suite.check("udp.multicast.ttl.returned", (pcall(receiver.setoption, receiver, "ip-multicast-ttl", 1)))
	sender:close()
	receiver:close()
end

local function checkMime()
	local everyByte = {}
	for i = 0, 255 do
		everyByte[#everyByte + 1] = string.char(i)
	end
	everyByte = table.concat(everyByte)
	suite.check("mime.version", mime._VERSION)
	suite.check("mime.b64", (mime.b64(everyByte)))
	suite.check("mime.b64.back", mime.unb64((mime.b64(everyByte))) == everyByte)
	for i, text in ipairs({ "", "a", "ab", "abc", "abcd" }) do
		suite.check("mime.b64.length" .. (i - 1), tostring((mime.b64(text))) .. "|" .. tostring((mime.b64(text, ""))))
	end
	suite.check("mime.qp", (mime.qp("a=b\t \r\n\195\177 \0", "")))
	suite.check("mime.unqp", (mime.unqp("a=3Db=\r\n=C3=B1 =ZZ", "")))
	suite.check("mime.wrp", (mime.wrp(10, "0123456789abcdefghij", 10)))
	suite.check("mime.eol", (mime.eol(0, "a\nb\r\nc\rd", "\r\n")))
	suite.check("mime.dot", (mime.dot(2, ".a\r\n.b\r\n")))
end

-- Each section runs on its own: an error in one is its ".completed" value, and the others still run.
local function section(name, body, ...)
	local ok, err = pcall(body, ...)
	suite.check(name .. ".completed", ok or tostring(err):gsub("^.*:%d+: ", ""))
end

suite.run(function()
	suite.check("version", socket._VERSION)
	suite.check("setsize", socket._SETSIZE)
	section("resolver", checkResolver)
	section("bind", checkBind)
	section("large", checkLargeTransfer)
	section("udp", checkUdp)
	section("mime", checkMime)
end)
