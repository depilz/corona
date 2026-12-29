-- LuaSocket on 127.0.0.1 only: tcp, udp, select, dns, http, url, mime and ltn12. Ports are free ones chosen by the
-- system and printed as PORT.
local suite = require("harness")
local socket = require("socket")
local http = require("socket.http")
local url = require("socket.url")
local mime = require("mime")
local ltn12 = require("ltn12")

local LOOPBACK = "127.0.0.1"
local TIMEOUT = 5
local BASE64_ALL = 344

local function describe(value)
	if type(value) == "table" or type(value) == "userdata" or type(value) == "function" then
		return type(value)
	end
	return value
end

-- Prints how many values a call returned, and each one.
local function checkResults(name, ...)
	local count = select("#", ...)
	suite.check(name .. ".count", count)
	for i = 1, count do
		suite.check(name .. "." .. i, describe((select(i, ...))))
	end
end

local function checkModules()
	suite.check("version", socket._VERSION)
	suite.check("core", require("socket.core") == socket)
	for _, name in ipairs({ "socket.ftp", "socket.smtp", "socket.tp", "socket.headers" }) do
		suite.check("require." .. name, type(require(name)))
	end
	for _, name in ipairs({ "socket", "mime", "ltn12", "mbox" }) do
		suite.check("global." .. name, type(rawget(_G, name)))
	end
end

local function checkTime()
	local before = socket.gettime()
	suite.check("gettime.type", type(before))
	suite.check("gettime.count", select("#", socket.gettime()))
	suite.check("gettime.isWallClock", math.abs(before - os.time()) <= 2)
	socket.sleep(0.05)
	suite.check("sleep", socket.gettime() - before >= 0.045)
end

local function checkTcp()
	local server = assert(socket.bind(LOOPBACK, 0))
	server:settimeout(TIMEOUT)
	local host, port, family = server:getsockname()
	suite.check("tcp.sockname.host", host)
	suite.check("tcp.sockname.port.type", type(port))
	suite.check("tcp.sockname.family", family)
	suite.check("tcp.server.class", tostring(server):match("^[^:]+"))

	local client = assert(socket.connect(LOOPBACK, port))
	local peer = assert(server:accept())
	client:settimeout(TIMEOUT)
	peer:settimeout(TIMEOUT)
	suite.check("tcp.client.class", tostring(client):match("^[^:]+"))
	-- getsockname gives the port as text and getpeername as a number.
	local peerHost, peerPort = client:getpeername()
	suite.check("tcp.peername.host", peerHost)
	suite.check("tcp.peername.port.type", type(peerPort))
	suite.check("tcp.peername.port", peerPort == tonumber(port))

	checkResults("tcp.send", client:send("line 1\r\nline 2\nabcdef"))
	checkResults("tcp.receive.line", peer:receive())
	checkResults("tcp.receive.prefix", peer:receive("*l", "> "))
	checkResults("tcp.receive.number", peer:receive(4))
	peer:settimeout(0.05)
	checkResults("tcp.receive.timeout", peer:receive(5))
	checkResults("tcp.receive.badPattern", pcall(peer.receive, peer, "x"))
	peer:settimeout(TIMEOUT)
	checkResults("tcp.send.range", client:send("0123456789", 3, 6))
	checkResults("tcp.send.fromEnd", client:send("0123456789", -2))
	checkResults("tcp.shutdown", client:shutdown("send"))
	checkResults("tcp.receive.all", peer:receive("*a"))
	checkResults("tcp.receive.closed", peer:receive())

	suite.check("tcp.keepalive.set", client:setoption("keepalive", true))
	suite.check("tcp.keepalive.get", client:getoption("keepalive"))
	suite.check("tcp.nodelay.set", client:setoption("tcp-nodelay", true))
	suite.check("tcp.nodelay.get", client:getoption("tcp-nodelay"))
	suite.check("tcp.reuseaddr.get", server:getoption("reuseaddr"))
	suite.check("tcp.linger.set", client:setoption("linger", { on = true, timeout = 1 }))
	checkResults("tcp.option.unknown", pcall(client.setoption, client, "nope", true))
	local received, sent, age = client:getstats()
	suite.check("tcp.stats", ("%d %d %s"):format(received, sent, type(age)))

	checkResults("tcp.close", client:close())
	checkResults("tcp.close.twice", client:close())
	checkResults("tcp.send.afterClose", client:send("x"))
	suite.check("tcp.close.wrongObject", (pcall(client.close, {})))
	peer:close()

	server:settimeout(0)
	checkResults("tcp.accept.timeout", server:accept())
	server:close()
	checkResults("tcp.connect.refused", socket.connect(LOOPBACK, port))
end

local function checkUdp()
	local receiver = assert(socket.udp())
	receiver:settimeout(TIMEOUT)
	checkResults("udp.setsockname", receiver:setsockname(LOOPBACK, 0))
	local _, port = receiver:getsockname()

	local fresh = assert(socket.udp())
	suite.check("udp.fresh.class", tostring(fresh):match("^[^:]+"))
	checkResults("udp.fresh.sendto", fresh:sendto("first", LOOPBACK, port))
	receiver:settimeout(0.5)
	local data, host, fromPort = receiver:receivefrom()
	suite.check("udp.fresh.arrived", data)
	suite.check("udp.fresh.host", data and host)
	suite.check("udp.fresh.port.type", data and type(fromPort))
	receiver:settimeout(TIMEOUT)
	fresh:close()

	local bound = assert(socket.udp())
	bound:setsockname(LOOPBACK, 0)
	checkResults("udp.bound.sendto", bound:sendto("second", LOOPBACK, port))
	checkResults("udp.bound.receive", receiver:receive())
	bound:close()

	local connected = assert(socket.udp())
	checkResults("udp.setpeername", connected:setpeername(LOOPBACK, port))
	suite.check("udp.connected.class", tostring(connected):match("^[^:]+"))
	checkResults("udp.connected.send", connected:send("0123456789"))
	checkResults("udp.receive.cut", receiver:receive(4))
	connected:close()
	receiver:settimeout(0.05)
	checkResults("udp.receive.timeout", receiver:receive())
	receiver:close()
end

local function checkSelectAndDns()
	local server = assert(socket.bind(LOOPBACK, 0))
	local _, port = server:getsockname()
	local readable, writable, message = socket.select({ server }, nil, 0)
	suite.check("select.idle", ("%d %d %s"):format(#readable, #writable, tostring(message)))
	local client = assert(socket.connect(LOOPBACK, port))
	-- The client can be writable a moment before the server sees the connection, and one of them is enough for select.
	socket.select({ server }, nil, TIMEOUT)
	readable, writable, message = socket.select({ server }, { client }, TIMEOUT)
	suite.check("select.ready", ("%d %d %s"):format(#readable, #writable, tostring(message)))
	suite.check("select.byObject", readable[server] == 1 and writable[client] == 1)
	client:close()
	server:close()
	-- A name, not an address: an address is looked up backwards, which macOS can hold until its Local Network prompt is
	-- answered.
	suite.check("dns.toip", (socket.dns.toip("localhost")))
	suite.check("dns.getaddrinfo", socket.dns.getaddrinfo(LOOPBACK)[1].addr)
end

local function checkExceptions()
	checkResults("try", socket.try(1, 2))
	checkResults("protect.try", socket.protect(function()
		socket.try(nil, "reason")
	end)())
	checkResults("protect.error", pcall(socket.protect(function()
		error("plain", 0)
	end)))
	local finalized = false
	checkResults("newtry", socket.protect(function()
		socket.newtry(function()
			finalized = true
		end)(nil, "reason")
	end)())
	suite.check("newtry.finalized", finalized)
	checkResults("skip", socket.skip(1, "a", "b", "c"))
end

-- Reads one request from the connection: its first line, headers and body.
local function readRequest(connection)
	local request = { line = assert(connection:receive()), headers = {} }
	for line in function() return assert(connection:receive()) end do
		if line == "" then
			break
		end
		local name, value = line:match("^([^:]+):%s*(.*)$")
		request.headers[name:lower()] = value
	end
	local length = tonumber(request.headers["content-length"])
	if length then
		request.body = connection:receive(length)
	end
	return request
end

-- A server inside the case. Its client socket serves one request, with the next reply, the first time http.request
-- reads: everything runs in this one thread.
local function newServer(replies)
	local listener = assert(socket.bind(LOOPBACK, 0))
	listener:settimeout(TIMEOUT)
	local _, port = listener:getsockname()
	local server = { port = port, requests = {}, connections = 0 }

	function server.create()
		local client = assert(socket.tcp())
		local served = false
		server.connections = server.connections + 1
		local wrapper = {}
		for _, name in ipairs({ "settimeout", "connect", "send", "close" }) do
			wrapper[name] = function(_, ...)
				return client[name](client, ...)
			end
		end
		function wrapper:receive(...)
			if not served then
				served = true
				local connection = assert(listener:accept())
				connection:settimeout(TIMEOUT)
				server.requests[#server.requests + 1] = readRequest(connection)
				connection:send((replies[#server.requests]:gsub("PORT", port)))
				connection:close()
			end
			return client:receive(...)
		end
		return wrapper
	end

	function server.close()
		listener:close()
	end

	function server.url(path)
		return "http://" .. LOOPBACK .. ":" .. port .. path
	end

	return server
end

local OK = "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nbody"

local function redirectTo(location)
	return "HTTP/1.1 302 Found\r\nLocation: " .. location .. "\r\nContent-Length: 0\r\n\r\n"
end

-- One http.request against the server above. Prints the results and the request lines the server read.
local function checkRequest(name, replies, options)
	local server = newServer(replies)
	local body = {}
	options.url = options.address and options.address:gsub("PORT", server.port) or server.url(options.path)
	options.address, options.path = nil, nil
	options.create = server.create
	options.sink = ltn12.sink.table(body)
	local ok, result, code, headers, status = pcall(http.request, options)
	suite.check(name .. ".returned", ok)
	suite.check(name .. ".result", ok and result)
	suite.check(name .. ".code", code)
	suite.check(name .. ".status", status)
	suite.check(name .. ".body", table.concat(body))
	local lines = {}
	for i, request in ipairs(server.requests) do
		lines[i] = request.line
	end
	suite.check(name .. ".lines", (table.concat(lines, " | "):gsub(server.port, "PORT")))
	server.close()
	return server.requests[1], headers, server
end

local function checkHttpClient()
	suite.check("http.timeout", http.TIMEOUT)
	http.TIMEOUT = TIMEOUT

	local body, code, headers, status = http.request(suite.server .. "fixture.txt")
	suite.check("http.get.body", body)
	suite.check("http.get.code", code)
	suite.check("http.get.length", headers["content-length"])
	suite.check("http.get.status", status)
	suite.check("http.missing.code", select(2, http.request(suite.server .. "missing.txt")))

	local request, _, server = checkRequest("http.plain", { OK }, { path = "/a/b?c=d&e" })
	suite.check("http.plain.host", (request.headers.host:gsub(server.port, "PORT")))
	suite.check("http.plain.userAgent", request.headers["user-agent"] == socket._VERSION)
	suite.check("http.plain.connection", request.headers.connection)
	suite.check("http.plain.te", request.headers.te)

	checkRequest("http.head", { "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\n" }, { path = "/a", method = "HEAD" })
	checkRequest("http.escaped", { OK }, { path = "/a b/caf\195\169/[c]" })
	checkRequest("http.upperScheme", { OK }, { address = "HTTP://127.0.0.1:PORT/x" })
	checkRequest("http.noPath", { OK }, { address = "http://127.0.0.1:PORT" })
	checkRequest("http.chunked", {
		"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n2\r\nde\r\n0\r\n\r\n",
	}, { path = "/chunked" })
	checkRequest("http.noContent", { "HTTP/1.1 204 No Content\r\n\r\n" }, { path = "/none" })
	checkRequest("http.untilClosed", { "HTTP/1.0 200 OK\r\n\r\nto the end" }, { path = "/old" })
	checkRequest("http.continue", { "HTTP/1.1 100 Continue\r\n\r\n" .. OK }, { path = "/continue" })

	request = checkRequest("http.post", { OK }, {
		path = "/post", method = "POST", source = ltn12.source.string("a=1"), headers = { ["content-length"] = 3 },
	})
	suite.check("http.post.sent", request.body)
	request = checkRequest("http.postNoLength", { OK }, {
		path = "/post", method = "POST", source = ltn12.source.string("a=1"),
	})
	suite.check("http.postNoLength.transferEncoding", request.headers["transfer-encoding"])

	checkRequest("http.redirect", { redirectTo("http://127.0.0.1:PORT/next"), OK }, { path = "/first" })
	checkRequest("http.redirectRelative", { redirectTo("next?q"), OK }, { path = "/a/first" })
	checkRequest("http.redirectOff", { redirectTo("/next") }, { path = "/first", redirect = false })
	checkRequest("http.redirectOtherScheme", { redirectTo("https://127.0.0.1:PORT/next") }, { path = "/first" })
	local options = { path = "/first" }
	local _, _, redirected = checkRequest("http.redirectOwnCreate", { redirectTo("/next"), OK }, options)
	suite.check("http.redirectOwnCreate.connections", redirected.connections)
	suite.check("http.redirectOwnCreate.kept", options.create == redirected.create)

	local closed = assert(socket.bind(LOOPBACK, 0))
	local _, port = closed:getsockname()
	closed:close()
	checkResults("http.refused", http.request("http://127.0.0.1:" .. port .. "/"))
	-- There is no TLS here: what counts is that the call returns instead of raising.
	suite.check("http.https.returned", (pcall(http.request, "https://127.0.0.1:" .. port .. "/")))
	checkResults("http.noHost.result", (http.request("")))
end

local function checkUrl()
	local parts = url.parse("http://user:secret@example.com:8080/a/b;c?d=e#f")
	for _, name in ipairs({ "scheme", "authority", "user", "password", "host", "port", "path", "params", "query",
		"fragment" }) do
		suite.check("url.parse." .. name, parts[name])
	end
	suite.check("url.build", url.build(parts))
	suite.check("url.build.escapes", url.build({ scheme = "http", host = "example.com", path = "/a b/\195\169" }))
	suite.check("url.escape", (url.escape("a b/c+\195\169~")))
	suite.check("url.unescape", (url.unescape("a%20b%2Fc%c3%a9")))
	suite.check("url.parse_path", table.concat(url.parse_path("/a%20b/c/"), "|"))
	suite.check("url.build_path", url.build_path({ "a b", "c", is_absolute = 1 }))
	local base = "http://example.com/a/b/c?d"
	for i, relative in ipairs({ "g", "./g", "g/", "/g", "?y", "g?y", "#s", "..", "../g", "../../g", "g?y/./x",
		"g#s/../x", "http://example.org/z", "//example.org/z" }) do
		suite.check("url.absolute." .. i, url.absolute(base, relative))
	end
end

local function checkMime()
	local bytes = {}
	for i = 0, 255 do
		bytes[#bytes + 1] = string.char(i)
	end
	local all = table.concat(bytes)
	checkResults("mime.b64", mime.b64("abcd"))
	checkResults("mime.b64.whole", mime.b64("abc"))
	checkResults("mime.b64.end", mime.b64("abcd", nil))
	checkResults("mime.b64.empty", mime.b64(""))
	checkResults("mime.b64.none", mime.b64(nil))
	checkResults("mime.b64.table", pcall(mime.b64, {}))
	suite.check("mime.b64.all.length", #(mime.b64(all)) == BASE64_ALL)
	suite.check("mime.b64.all.back", (mime.unb64((mime.b64(all)))) == all)
	checkResults("mime.unb64", mime.unb64("YWJj\nZA=="))
	checkResults("mime.unb64.partial", mime.unb64("YWJjZ"))
	checkResults("mime.qp", mime.qp("a=\195\169 b"))
	suite.check("mime.unqp", (mime.unqp("=3D=C3=A9 x=\r\ny")))
	checkResults("mime.wrp", mime.wrp(4, "abcdefgh", 4))
	checkResults("mime.eol", mime.eol(0, "a\nb\r\nc"))
	checkResults("mime.dot", mime.dot(2, ".a\r\n.b"))
end

local function checkLtn12()
	local out = {}
	local source = ltn12.source.chain(ltn12.source.string(("text "):rep(30)), mime.encode("base64"))
	checkResults("ltn12.pump", ltn12.pump.all(source, ltn12.sink.chain(mime.wrap("base64", 40), (ltn12.sink.table(out)))))
	suite.check("ltn12.wrapped", table.concat(out))
	local back = {}
	ltn12.pump.all(ltn12.source.string(table.concat(out)), ltn12.sink.chain(mime.decode("base64"), (ltn12.sink.table(back))))
	suite.check("ltn12.back", table.concat(back) == ("text "):rep(30))
	out = {}
	ltn12.pump.all(ltn12.source.cat(ltn12.source.string("a"), ltn12.source.empty(), ltn12.source.string("b")),
		(ltn12.sink.table(out)))
	suite.check("ltn12.cat", table.concat(out))

	local name = system.pathForFile("socket-case.txt", system.TemporaryDirectory)
	ltn12.pump.all(ltn12.source.string("in a file"), ltn12.sink.file(io.open(name, "w")))
	out = {}
	ltn12.pump.all(ltn12.source.file(io.open(name, "r")), (ltn12.sink.table(out)))
	suite.check("ltn12.file", table.concat(out))
	suite.check("ltn12.file.removed", os.remove(name))
	checkResults("ltn12.source.error", ltn12.source.error("reason")())
end

-- An option name longer than any real one. Last, because it ended the app with LuaSocket 3.0-rc1.
local function checkLongOptionName()
	local name = ("n"):rep(200)
	for _, kind in ipairs({ "tcp", "udp" }) do
		local object = assert(socket[kind]())
		for _, method in ipairs({ "setoption", "getoption" }) do
			local ok, message = pcall(object[method], object, name, true)
			suite.check("longOption." .. kind .. "." .. method, ok)
			suite.check("longOption." .. kind .. "." .. method .. ".message", (tostring(message):gsub("n+n", "N")))
		end
		object:close()
	end
end

suite.run(function()
	checkModules()
	checkTime()
	checkTcp()
	checkUdp()
	checkSelectAndDns()
	checkExceptions()
	checkHttpClient()
	checkUrl()
	checkMime()
	checkLtn12()
	checkLongOptionName()
end)
