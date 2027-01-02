-- Prints "NETCASE <name> <fields>" per case, then "NETDONE <n>", for run.sh and run-mac.sh; never print values that change per run.

local launchArgs = ...
-- run-mac.sh writes options.lua: its server's addresses and how to exit; run.sh passes intent extras instead.
local hasOptions, options = pcall(require, "options")
if not hasOptions then options = {} end
local extras = launchArgs and launchArgs.androidIntent and launchArgs.androidIntent.extras or options
local lfs = require("lfs")

local MAIN = options.main or "https://localhost"                  -- main origin, port 443
local OTHER = options.other or "https://127.0.0.1"                -- another origin on the same server
local H1 = options.h1 or "https://localhost:9446"                 -- speaks HTTP/1.1 only
local UNTRUSTED = options.untrusted or "https://localhost:9444"   -- certificate from an unknown authority
local PINNED = options.pinned or "https://10.0.2.2:19445"         -- pinned to a key the server does not have
local HOLD = options.hold or "https://localhost:9447"             -- accepts and never answers the handshake
local CLEAR = options.clear or "http://127.0.0.1:9080"
local UNHEARD = options.unheard                                   -- per origin, a port that resets a connection idle for 700 ms
local REFUSED = "http://127.0.0.1:9"
local TMP = system.TemporaryDirectory

local function out(...) print(table.concat({ ... }, " ")) end

-- Values ------------------------------------------------------------------------------------------------

local function checksum(s)
	local a, b = 1, 0
	for i = 1, #s do a = (a + s:byte(i)) % 65521; b = (b + a) % 65521 end
	return b * 65536 + a
end

local function literal(s)
	return "[" .. s:gsub("[%c\128-\255%[%]]", function(c) return ("\\%d"):format(c:byte()) end) .. "]"
end

local function value(s, always)
	if always or #s <= 64 then return literal(s) end
	return #s .. ":" .. checksum(s)
end

local KEEP = { ["http-status-line"] = true, ["content-type"] = true, ["content-length"] = true, ["content-encoding"] = true,
	etag = true, ["set-cookie"] = true, location = true, ["www-authenticate"] = true, ["x-mixed-case"] = true, ["cache-control"] = true }

local function headers(h)
	local names, kept = {}, {}
	for k, v in pairs(h) do
		names[#names + 1] = k
		if KEEP[k:lower()] then kept[#kept + 1] = k .. "=" .. literal(tostring(v)) end
	end
	table.sort(names); table.sort(kept)
	local lookup = h["Content-Type"] or h["content-type"]
	return "hn=" .. literal(table.concat(names, ",")) .. " hv=" .. table.concat(kept, ",") ..
		" ci=" .. tostring(lookup ~= nil and h["CONTENT-TYPE"] ~= nil)
end

local function event(e)
	local t = { "st=" .. tostring(e.status), "err=" .. tostring(e.isError) }
	if e.responseType then t[#t + 1] = "rt=" .. e.responseType end
	local r = e.response
	if type(r) == "string" then t[#t + 1] = "resp=" .. value(r, e.isError)
	elseif type(r) == "table" then
		t[#t + 1] = "file=" .. tostring(r.filename) .. "," .. tostring(r.baseDirectory == TMP)
	end
	t[#t + 1] = "bt=" .. tostring(e.bytesTransferred) .. " be=" .. tostring(e.bytesEstimated)
	t[#t + 1] = "url=" .. literal(tostring(e.url))
	if e.responseHeaders then t[#t + 1] = headers(e.responseHeaders) end
	return table.concat(t, " ")
end

-- Collapses repeated phases: "began,progress+,ended".
local function phases(list)
	local t = {}
	for _, e in ipairs(list) do
		local p = e.phase
		if t[#t] == p or t[#t] == p .. "+" then t[#t] = p .. "+" else t[#t + 1] = p end
	end
	return table.concat(t, ",")
end

local function band(ms) return "~" .. math.floor((ms + 500) / 1000) .. "s" end

local function readFile(name)
	local f = io.open(system.pathForFile(name, TMP), "rb")
	if not f then return nil end
	local s = f:read("*a"); f:close(); return s
end

local function writeFile(name, s)
	local f = io.open(system.pathForFile(name, TMP), "wb"); f:write(s); f:close()
end

local function isTemp(f) return f:match("%.tmp$") or f:match("^download%-%x+%-") end

local function tempFiles()
	local n = 0
	for f in lfs.dir(system.pathForFile("", TMP)) do if isTemp(f) then n = n + 1 end end
	return n
end

local function fileState(name)
	local s = readFile(name)
	return "target=" .. (s and value(s) or "none") .. " tmp=" .. tempFiles()
end

-- Runner ------------------------------------------------------------------------------------------------

local cases, current, exitRunning = {}, nil, nil
-- The t16 cases run only where options.lua names the server: on the Mac.
local function case(name, fn, limit)
	if name:find("^t16%.") and not options.main then return end
	cases[#cases + 1] = { name = name, fn = fn, limit = limit or 30000 }
end

local function after(ms, fn) timer.performWithDelay(ms, fn) end

-- The context a case gets: its own URLs, the server's record of its hops, and done().
local function context(c, finish)
	local ctx = { name = c.name }
	function ctx.url(action, query, base)
		return (base or MAIN) .. "/c/" .. c.name .. "/" .. action .. (query and ("?" .. query) or "")
	end
	function ctx.hops(cb, cancelAt)
		local q = "c=" .. c.name .. (cancelAt and ("&cd=" .. cancelAt) or "")
		network.request(CLEAR .. "/hops?" .. q, "GET", function(e) cb(e.isError and "unreachable" or e.response) end)
	end
	function ctx.done(line) finish(c, line) end
	return ctx
end

local function runFrom(i)
	local c = cases[i]
	if not c then
		out("NETDONE", #cases)
		if extras.exit == "1" then after(500, native.requestExit)
		elseif extras.exit == "running" then after(500, exitRunning) end
		return
	end
	current = c
	local function finish(which, line)
		if current ~= which then return end
		current = nil
		out("NETCASE", which.name, line)
		after(100, function() runFrom(i + 1) end)
	end
	after(c.limit, function() finish(c, "TIMEOUT") end)
	local ok, err = pcall(c.fn, context(c, finish))
	if not ok then finish(c, "FAILED " .. literal(tostring(err))) end
end

-- A sync point for run.sh: it acts on the line (HOME, kill -3, ...), the case waits a fixed time.
local function sync(tag) out("NETSYNC", tag) end

-- Helpers -----------------------------------------------------------------------------------------------

-- One request; the line is the ended event, the phases and what the server saw.
local function one(ctx, url, method, params)
	local list = {}
	network.request(url, method, function(e)
		list[#list + 1] = e
		if e.phase ~= "ended" then return end
		after(300, function()
			ctx.hops(function(h) ctx.done(event(e) .. " ph=" .. phases(list) .. " hops=" .. literal(h)) end)
		end)
	end, params)
end

local function simple(name, action, method, params, query, base)
	case(name, function(ctx) one(ctx, ctx.url(action, query, base), method, params) end)
end

local function urlencode(s) return (s:gsub("[^%w%-%._~]", function(c) return ("%%%02X"):format(c:byte()) end)) end

local block = {}
for i = 0, 255 do block[#block + 1] = string.char(i) end
block = table.concat(block)
local function bytes(n) return block:rep(math.ceil(n / 256)):sub(1, n) end

-- T1: methods, bodies and answers -----------------------------------------------------------------------

writeFile("up.bin", bytes(3000))

simple("t1.get-text", "text", "GET")
simple("t1.get-json", "json", "GET")
simple("t1.get-utf8", "utf8", "GET")
simple("t1.get-lines", "lines", "GET")
simple("t1.get-binary", "bin", "GET")
simple("t1.get-big", "big", "GET")
simple("t1.get-headers", "hdr", "GET")
simple("t1.get-401", "auth", "GET")
simple("t1.get-gzip", "gz", "GET")
simple("t1.get-204", "status", "GET", nil, "s=204")
simple("t1.get-404", "status", "GET", nil, "s=404")
simple("t1.get-500", "status", "GET", nil, "s=500")
simple("t1.head", "text", "HEAD")
simple("t1.get-with-body", "echo", "GET", { headers = { ["X-App"] = "1" }, body = "abc" })
simple("t1.delete-with-body", "echo", "DELETE", { body = "abc" })
simple("t1.post-default", "echo", "POST", { body = "a=1" })
simple("t1.post-text", "echo", "POST", { headers = { ["X-App"] = "1" }, body = "abc" })
simple("t1.post-json", "echo", "POST", { headers = { ["Content-Type"] = "application/json" }, body = '{"a":1}' })
simple("t1.post-binary", "echo", "POST", { bodyType = "binary", body = bytes(256) })
simple("t1.post-file", "echo", "POST", { headers = { ["Content-Type"] = "application/octet-stream" },
	body = { filename = "up.bin", baseDirectory = TMP } })
simple("t1.put", "echo", "PUT", { headers = { ["Content-Type"] = "text/plain" }, body = "put" })
simple("t1.patch", "echo", "PATCH", { headers = { ["Content-Type"] = "text/plain" }, body = "patch" })
simple("t1.delete", "echo", "DELETE")
simple("t1.user-agent", "echo", "GET", { headers = { ["User-Agent"] = "NetTest/1" } })
simple("t1.http", "text", "GET", nil, nil, CLEAR)
simple("t1.http1-only", "text", "GET", nil, nil, H1)
simple("t1.progress-download", "drip", "GET", { progress = "download" }, "n=12&ms=200")
simple("t1.progress-upload", "slowread", "POST", { progress = "upload", bodyType = "binary",
	headers = { ["Content-Type"] = "application/octet-stream" }, body = bytes(300000) })

case("t1.upload", function(ctx)
	local list = {}
	network.upload(ctx.url("echo"), "POST", function(e)
		list[#list + 1] = e
		if e.phase == "ended" then ctx.hops(function(h) ctx.done(event(e) .. " ph=" .. phases(list) .. " hops=" .. literal(h)) end) end
	end, "up.bin", TMP, "application/octet-stream")
end)

case("t1.nil-listener", function(ctx)
	network.request(ctx.url("echo"), "POST", nil, { headers = { ["X-App"] = "1" }, body = "abc" })
	after(1500, function() ctx.hops(function(h) ctx.done("hops=" .. literal(h)) end) end)
end)

case("t1.coroutine-ended", function(ctx)
	local co
	co = coroutine.create(function()
		network.request(ctx.url("delay", "ms=300"), "GET", function(e)
			ctx.done("co=" .. coroutine.status(co) .. " " .. event(e))
		end)
	end)
	coroutine.resume(co)
end)

local raised = 0
Runtime:addEventListener("unhandledError", function() raised = raised + 1; return true end)

case("t1.listener-raises", function(ctx)
	local before = raised
	network.request(ctx.url("text"), "GET", function() error("raised on purpose") end)
	after(1500, function()
		network.request(ctx.url("text"), "GET", function(e) ctx.done("caught=" .. (raised - before) .. " next=" .. tostring(e.status)) end)
	end)
end)

-- T2: downloads and bodies that end early ---------------------------------------------------------------

local function download(name, action, query, method)
	case(name, function(ctx)
		local file = name .. ".bin"
		writeFile(file, "old")
		network.download(ctx.url(action, query), method or "GET", function(e)
			if e.phase ~= "ended" then return end
			after(300, function() ctx.done(event(e) .. " " .. fileState(file)) end)
		end, file, TMP)
	end)
end

download("t2.download", "bin")
download("t2.download-404", "status", "s=404")
download("t2.download-dropped", "cut")
download("t2.download-short", "short", "how=clean")
simple("t2.dropped", "cut", "GET")
simple("t2.short-clean", "short", "GET", nil, "how=clean")
simple("t2.short-clean-nolength", "short", "GET", nil, "how=clean&len=0")
simple("t2.short-clean-gzip", "shortgz", "GET", nil, "how=clean")
simple("t2.short-drop-gzip", "shortgz", "GET", nil, "how=drop")
simple("t2.short-clean-gzip-nolength", "shortgz", "GET", nil, "how=clean&len=0")

-- T3: redirects; hops= shows what each hop carried and its exact address --------------------------------

local function redirect(name, status, to, method, params)
	case(name, function(ctx)
		local target = to(ctx)
		one(ctx, ctx.url("r", "s=" .. status .. (target and ("&to=" .. urlencode(target)) or "")), method, params)
	end)
end

local same = function(ctx) return "/c/" .. ctx.name .. "/echo" end
local other = function(ctx) return OTHER .. "/c/" .. ctx.name .. "/echo" end
local textBody = { headers = { ["X-App"] = "1", ["Content-Type"] = "text/plain" }, body = "abc" }
local fileBody = { headers = { ["X-App"] = "1", ["Content-Type"] = "application/octet-stream" },
	body = { filename = "up.bin", baseDirectory = TMP } }

for _, s in ipairs({ 301, 302, 303, 307, 308 }) do
	redirect("t3." .. s .. "-same-post", s, same, "POST", textBody)
	redirect("t3." .. s .. "-other-post", s, other, "POST", textBody)
	redirect("t3." .. s .. "-same-head", s, same, "HEAD", {})
end
redirect("t3.307-same-file", 307, same, "POST", fileBody)
redirect("t3.308-same-file", 308, same, "POST", fileBody)
redirect("t3.302-relative", 302, function() return "echo" end, "GET", { headers = { ["X-App"] = "1" } })
redirect("t3.302-no-location", 302, function() return nil end, "GET")
redirect("t3.302-rewritten", 302, function(ctx) return "/c/" .. ctx.name .. "/x/../echo?q=a%20b&r='x'" end, "GET")
redirect("t3.302-not-followed", 302, same, "GET", { handleRedirects = false })
simple("t3.9-in-a-row", "chain", "GET", nil, "n=9")
simple("t3.10-in-a-row", "chain", "GET", nil, "n=10")

-- T4: timeouts ------------------------------------------------------------------------------------------

local function timed(name, url, method, params)
	case(name, function(ctx)
		local t0 = system.getTimer()
		network.request(url(ctx), method, function(e)
			if e.phase == "ended" then ctx.done(event(e) .. " took=" .. band(system.getTimer() - t0)) end
		end, params)
	end)
end

timed("t4.silent-server", function(ctx) return ctx.url("stall") end, "GET", { timeout = 2 })
timed("t4.silent-handshake", function(ctx) return ctx.url("text", nil, HOLD) end, "GET", { timeout = 2 })
timed("t4.refused", function(ctx) return ctx.url("text", nil, REFUSED) end, "GET", { timeout = 2 })
timed("t4.slow-body", function(ctx) return ctx.url("drip", "n=10&ms=500") end, "GET", { timeout = 2 })
timed("t4.slow-upload", function(ctx) return ctx.url("slowread") end, "POST", { timeout = 2, bodyType = "binary",
	headers = { ["Content-Type"] = "application/octet-stream" }, body = bytes(1000000) })
timed("t4.no-limit", function(ctx) return ctx.url("delay", "ms=3000") end, "GET", { timeout = 0 })

-- T5: cancel; no event may follow it --------------------------------------------------------------------

local function cancelled(name, action, query, method, params, at, base, prelude)
	case(name, function(ctx)
		if prelude then prelude() end
		local events, afterCancel, answer, cancelledAt = 0, 0, nil, nil
		local id
		id = network.request(ctx.url(action, query, base), method, function(e)
			events = events + 1
			if cancelledAt then afterCancel = afterCancel + 1 end
		end, params)
		local function stop() answer = network.cancel(id); cancelledAt = at end
		if at == 0 then stop() else after(at, stop) end
		after(at + 2000, function()
			local key = base == HOLD and "@hold" or nil
			local function report(h)
				ctx.done("cancel=" .. tostring(answer) .. " events=" .. events .. " after=" .. afterCancel .. " tmp=" .. tempFiles() .. " hops=" .. literal(h))
			end
			if key then
				network.request(CLEAR .. "/hops?c=@hold&cd=" .. at, "GET", function(e) report(e.response) end)
			else ctx.hops(report, at) end
		end)
	end)
end

cancelled("t5.queued", "stall", nil, "GET", { timeout = 10 }, 0)
cancelled("t5.connecting", "text", nil, "GET", { timeout = 10 }, 500, HOLD)
cancelled("t5.waiting", "stall", nil, "GET", { timeout = 10 }, 500)
cancelled("t5.mid-body", "drip", "n=30&ms=200", "GET", { timeout = 10 }, 1000)
cancelled("t5.mid-upload", "slowread", nil, "POST", { timeout = 10, progress = "upload", bodyType = "binary",
	headers = { ["Content-Type"] = "application/octet-stream" }, body = bytes(4000000) }, 1000)

case("t5.in-own-event", function(ctx)
	local events, answer = {}, nil
	network.request(ctx.url("drip", "n=10&ms=200"), "GET", function(e)
		events[#events + 1] = e
		if e.phase == "began" then answer = network.cancel(e.requestId) end
	end, { progress = "download" })
	after(3500, function() ctx.done("cancel=" .. tostring(answer) .. " ph=" .. phases(events)) end)
end)

case("t5.after-end", function(ctx)
	local id
	id = network.request(ctx.url("text"), "GET", function(e)
		after(100, function() ctx.done(event(e) .. " cancel=" .. tostring(network.cancel(id))) end)
	end)
end)

case("t5.not-an-id", function(ctx)
	local ok, answer = pcall(network.cancel, {})
	ctx.done("ok=" .. tostring(ok) .. " answer=" .. tostring(answer))
end)

case("t5.download", function(ctx)
	local file, events, answer = "t5.download.bin", 0, nil
	writeFile(file, "old")
	local id = network.download(ctx.url("drip", "n=30&ms=200"), "GET", function() events = events + 1 end, file, TMP)
	after(1000, function() answer = network.cancel(id) end)
	after(3000, function() ctx.done("cancel=" .. tostring(answer) .. " events=" .. events .. " " .. fileState(file)) end)
end)

-- T6: many at once --------------------------------------------------------------------------------------

case("t6.burst-300", function(ctx)
	local ended, ok = 0, 0
	for _ = 1, 300 do
		network.request(ctx.url("text"), "GET", function(e)
			ended = ended + 1
			if e.status == 200 and not e.isError then ok = ok + 1 end
			if ended == 300 then ctx.done("ended=" .. ended .. " ok=" .. ok) end
		end)
	end
end, 120000)

case("t6.stalled-40", function(ctx)
	local ended, otherTook = 0, nil
	for _ = 1, 40 do
		network.request(ctx.url("stall"), "GET", function(e)
			ended = ended + 1
			if ended == 40 then ctx.done("ended=" .. ended .. " other=" .. tostring(otherTook)) end
		end, { timeout = 6 })
	end
	after(500, function()
		local t0 = system.getTimer()
		network.request(ctx.url("text", nil, OTHER), "GET", function(e)
			otherTook = (system.getTimer() - t0 < 1000 and "<1s" or ">=1s") .. "," .. tostring(e.status)
		end)
	end)
end, 60000)

-- T7: what a burst leaves behind; run.sh reads the JNI references at each sync point ---------------------

local function burst(name, listener, cancel)
	case(name, function(ctx)
		collectgarbage("collect"); collectgarbage("stop")
		sync(name .. ".before")
		after(3000, function()
			local ended = 0
			for _ = 1, 300 do
				local id = network.request(ctx.url("text"), "GET", function(e) ended = ended + 1; listener(e) end)
				if cancel then network.cancel(id) end
			end
			-- A slow connection can take longer than the rest, so a missing end is only one that has not come after 40 s.
			local waited = 0
			local function check()
				waited = waited + 5000
				if not cancel and ended < 300 and waited < 40000 then return after(5000, check) end
				sync(name .. ".after")
				after(3000, function() collectgarbage("restart"); ctx.done("ended=" .. ended) end)
			end
			after(5000, check)
		end)
	end, 60000)
end

burst("t7.plain-300", function() end)
burst("t7.cancel-300", function() end, true)
burst("t7.raise-300", function() error("raised on purpose") end)

-- T7b: the request id -----------------------------------------------------------------------------------

local function probe(id)
	local okGet, got = pcall(function() return id:get() end)
	return "type=" .. type(id) .. " str=" .. tostring(id) .. " get=" .. (okGet and tostring(got) or "error")
end

case("t7b.during", function(ctx)
	local t, id = {}, nil
	id = network.request(ctx.url("text"), "GET", function(e)
		ctx.done(probe(id) .. " eq=" .. tostring(e.requestId == id) .. " raw=" .. tostring(rawequal(e.requestId, id)) ..
			" key=" .. tostring(t[e.requestId]) .. " evtype=" .. type(e.requestId))
	end)
	t[id] = "found"
end)

case("t7b.after-end", function(ctx)
	local id
	id = network.request(ctx.url("text"), "GET", function()
		after(200, function()
			local okSet = pcall(function() id:set(true) end)
			ctx.done(probe(id) .. " set=" .. tostring(okSet) .. " cancel=" .. tostring(network.cancel(id)))
		end)
	end)
end)

case("t7b.after-cancel", function(ctx)
	local id = network.request(ctx.url("delay", "ms=1000"), "GET", function() end)
	local before = probe(id)
	network.cancel(id)
	ctx.done("before=[" .. before .. "] after=[" .. probe(id) .. "]")
end)

case("t7b.set-true", function(ctx)
	local events = 0
	local id = network.request(ctx.url("delay", "ms=1000"), "GET", function() events = events + 1 end)
	local ok = pcall(function() id:set(true) end)
	after(2500, function() ctx.hops(function(h) ctx.done("set=" .. tostring(ok) .. " events=" .. events .. " hops=" .. literal(h)) end, 0) end)
end)

case("t7b.compare-and-set", function(ctx)
	local events = 0
	local id = network.request(ctx.url("delay", "ms=1000"), "GET", function() events = events + 1 end)
	local ok, r = pcall(function() return id:compareAndSet(false, true) end)
	after(2500, function() ctx.done("cas=" .. tostring(ok) .. "," .. tostring(r) .. " events=" .. events .. " " .. probe(id)) end)
end)

case("t7b.coroutine-ended", function(ctx)
	local t, id, co = {}, nil, nil
	co = coroutine.create(function()
		id = network.request(ctx.url("delay", "ms=300"), "GET", function(e)
			ctx.done("co=" .. coroutine.status(co) .. " eq=" .. tostring(e.requestId == id) .. " key=" .. tostring(t[e.requestId]) .. " " .. probe(id))
		end)
	end)
	coroutine.resume(co)
	t[id] = "found"
end)

-- T8: the gate; gate= is the rule that kept a hop off HttpEngine, or "open" --------------------------------

local function gateOf(e) return tostring(e.debug and e.debug.gate) end

-- A process's first requests go to HttpURLConnection while HttpEngine starts: ask until that is over.
local function warm(fn, tries)
	tries = tries or 0
	network.request(MAIN .. "/c/t8.warm/text", "GET", function(e)
		local g = e.debug and e.debug.gate
		if (g == "engine-not-ready" or g == "origin-busy") and tries < 40 then after(250, function() warm(fn, tries + 1) end)
		else fn() end
	end, { debug = true })
end

local function gatedOne(ctx, url, method, params, cb)
	params = params or {}
	params.debug = true
	network.request(url, method, function(e)
		if e.phase ~= "ended" then return end
		after(300, function() ctx.hops(function(h) cb("gate=" .. gateOf(e) .. " " .. event(e) .. " hops=" .. literal(h)) end) end)
	end, params)
end

local function gated(name, action, base, params)
	case(name, function(ctx) warm(function() gatedOne(ctx, ctx.url(action, nil, base), "GET", params, ctx.done) end) end)
end

gated("t8.open", "text")
gated("t8.other-port", "text", H1)
gated("t8.accept-encoding", "gz", nil, { headers = { ["Accept-Encoding"] = "gzip" } })
gated("t8.rewritten-url", "text?x=%2f")

-- up.bin by its content:// address: all of it must arrive, whatever the base directory.
local function content(name, baseDirectory)
	case(name, function(ctx)
		local path = system.pathForFile("up.bin", TMP):match("com%.example%.networktest(/.*)$")
		warm(function()
			gatedOne(ctx, ctx.url("echo"), "POST", { headers = { ["Content-Type"] = "application/octet-stream" },
				body = { filename = "content://com.example.networktest.files" .. path, baseDirectory = baseDirectory } }, ctx.done)
		end)
	end)
end

if system.getInfo("platform") == "android" then
	content("t8.content-body", nil)
	content("t8.content-body-with-directory", TMP)
end

-- Runs last in its process: the origin stays known as HTTP/1.1 only.
local function http1Origin(ctx)
	warm(function()
		network.request(CLEAR .. "/h1only?on=1", "GET", function()
			after(500, function()
				network.request(ctx.url("text"), "GET", function(first)
					gatedOne(ctx, ctx.url("text"), "GET", nil, function(line)
						network.request(CLEAR .. "/h1only?on=0", "GET", function()
							local status = first.responseHeaders and first.responseHeaders["HTTP-STATUS-LINE"]
							ctx.done("first=" .. gateOf(first) .. "," .. literal(tostring(status)) .. " " .. line)
						end)
					end)
				end, { debug = true })
			end)
		end)
	end)
end

-- T9: trust ---------------------------------------------------------------------------------------------

simple("t9.unknown-authority", "text", "GET", nil, nil, UNTRUSTED)
simple("t9.wrong-pin", "text", "GET", nil, nil, PINNED)

-- T10: leaving the app during a request; run.sh leaves and returns at each sync point --------------------

local resumed = 0
Runtime:addEventListener("system", function(e) if e.type == "applicationResume" then resumed = resumed + 1 end end)

local function away(name, action, query, params)
	case(name, function(ctx)
		local list, before = {}, resumed
		network.request(ctx.url(action, query), "GET", function(e) list[#list + 1] = e end, params)
		sync(name)
		local waited = 0
		local function check()
			waited = waited + 500
			if resumed > before or waited > 25000 then
				after(3000, function()
					local last = list[#list]
					ctx.done("resumed=" .. tostring(resumed > before) .. " ph=" .. phases(list) .. (last and (" " .. event(last)) or ""))
				end)
			else after(500, check) end
		end
		after(500, check)
	end, 40000)
end

away("t10.away-2s", "delay", "ms=1500")
away("t10.away-past-timeout", "stall", nil, { timeout = 2 })
away("t10.frozen", "delay", "ms=1500")

-- T12: refusals and empty errors; .engine rows go to HttpEngine, .huc rows keep gate=url --------------------------

local CLIENT = { engine = nil, huc = "x=%2f" }

-- The certificate's key changes with each run.sh prepare.
local function stable(s) return (s:gsub("(sha%d+/)[%w+/=]+", "%1-")) end

-- The main port answers with the named certificate while fn runs; fn ends with restore(line).
local function withCert(ctx, name, hold, fn)
	warm(function()
		network.request(CLEAR .. "/cert?use=" .. name .. "&hold=" .. hold, "GET", function()
			fn(function(line) network.request(CLEAR .. "/cert?use=leaf", "GET", function() ctx.done(stable(line)) end) end)
		end)
	end)
end

-- hops=[none]: the server never saw the request, so never its body.
local function refused(name, cert, method, client)
	case(name, function(ctx)
		withCert(ctx, cert, 0, function(restore)
			gatedOne(ctx, ctx.url("echo", CLIENT[client]), method, method == "POST" and { body = "abc" } or nil, restore)
		end)
	end)
end

local REFUSALS = { { "wrong-pin", "pinned" }, { "unknown-authority", "untrusted" }, { "other-host", "otherhost" }, { "expired", "expired" } }
for _, r in ipairs(REFUSALS) do
	for _, method in ipairs({ "GET", "POST" }) do
		for _, client in ipairs({ "engine", "huc" }) do
			refused("t12." .. r[1] .. "-" .. method:lower() .. "." .. client, r[2], method, client)
		end
	end
end

-- The server holds the handshake 2 s and the app cancels at 0.5 s; hold= says whether the connection closed while held.
local function cancelledInRefusal(name, client)
	case(name, function(ctx)
		withCert(ctx, "untrusted", 2000, function(restore)
			local events, answer = 0, nil
			local id = network.request(ctx.url("text", CLIENT[client]), "GET", function() events = events + 1 end)
			after(500, function() answer = network.cancel(id) end)
			after(3500, function()
				network.request(CLEAR .. "/hops?c=@hold&cd=500", "GET", function(e)
					restore("cancel=" .. tostring(answer) .. " events=" .. events .. " hold=" .. literal(tostring(e.response)))
				end)
			end)
		end)
	end)
end

cancelledInRefusal("t12.cancel-in-refusal.engine", "engine")
cancelledInRefusal("t12.cancel-in-refusal.huc", "huc")

for _, s in ipairs({ 404, 500 }) do
	for _, client in ipairs({ "engine", "huc" }) do
		case("t12.empty-" .. s .. "." .. client, function(ctx)
			warm(function() gatedOne(ctx, ctx.url("empty", "s=" .. s .. (CLIENT[client] and ("&" .. CLIENT[client]) or "")), "GET", nil, ctx.done) end)
		end)
	end
end

-- T13: progress of an upload that a redirect sends twice ---------------------------------------------------

-- Progress comes at most once a second, so each of the two uploads must take longer than that.
case("t13.upload-progress", function(ctx)
	warm(function()
		local list, last, isRising = {}, 0, true
		network.request(ctx.url("slowread", "to=" .. urlencode("/c/" .. ctx.name .. "/slowread")), "POST", function(e)
			list[#list + 1] = e
			if e.bytesTransferred < last then isRising = false end
			last = e.bytesTransferred
			if e.phase == "ended" then
				ctx.hops(function(h) ctx.done("gate=" .. gateOf(e) .. " rising=" .. tostring(isRising) .. " " .. event(e) .. " ph=" .. phases(list) .. " hops=" .. literal(h)) end)
			end
		end, { debug = true, progress = "upload", bodyType = "binary", headers = { ["Content-Type"] = "application/octet-stream" }, body = bytes(6000000) })
	end)
end)

-- T14: connections that are lost or closed; a request with a body must reach the server once -------------------------

for _, method in ipairs({ "POST", "PUT" }) do
	case("t14.lost-" .. method:lower(), function(ctx)
		warm(function()
			gatedOne(ctx, ctx.url("loseonce"), method, { body = "abc" }, function(line)
				local _, sent = line:gsub("/loseonce v", "")
				ctx.done("sent=" .. sent .. " " .. (line:gsub("Address@%x+", "Address@-")))
			end)
		end)
	end)
end

-- The server closed the idle connection and the device was told: the request must succeed.
case("t14.idle-closed-post", function(ctx)
	warm(function()
		network.request(ctx.url("closeidle"), "GET", function()
			after(2000, function() gatedOne(ctx, ctx.url("echo"), "POST", { body = "abc" }, ctx.done) end)
		end)
	end)
end)

-- The server closed the idle connection and the device was not told, because run.sh mutes the port meanwhile. Both clients send the
-- POST on the dead connection: the app gets an error, each client in its own words, and the server gets nothing.
case("t14.unheard-close-post", function(ctx)
	warm(function()
		sync("t14.mute")
		after(3000, function()
			network.request(CLEAR .. "/closeall", "GET", function()
				after(7000, function()
					sync("t14.unmute")
					after(2000, function()
						gatedOne(ctx, ctx.url("echo"), "POST", { body = "abc" }, function(line)
							local _, sent = line:gsub("/echo v", "")
							ctx.done("sent=" .. sent .. " err=" .. tostring(line:match(" err=(%a+)")))
						end)
					end)
				end)
			end)
		end)
	end)
end)

-- T16: cancels inside events, file names, headers, a status listener and lost connections ------------------------

-- Without the paths and texts that change per run.
local function failure(e)
	return "st=" .. tostring(e.status) .. " err=" .. tostring(e.isError) .. " rt=" .. tostring(e.responseType) .. " resp=" .. type(e.response)
end

case("t16.cancel-upload-began", function(ctx)
	local events, answer = {}, nil
	network.upload(ctx.url("slowread"), "POST", function(e)
		events[#events + 1] = e
		if e.phase == "began" and answer == nil then answer = network.cancel(e.requestId) end
	end, { progress = true }, "up.bin", TMP, "application/octet-stream")
	after(2500, function() ctx.done("cancel=" .. tostring(answer) .. " ph=" .. phases(events)) end)
end)

case("t16.cancel-download-progress", function(ctx)
	local file, events, answer = "t16.cancel.bin", {}, nil
	writeFile(file, "old")
	network.download(ctx.url("drip", "n=30&ms=200"), "GET", function(e)
		events[#events + 1] = e
		if e.phase == "progress" and answer == nil then answer = network.cancel(e.requestId) end
	end, { progress = true }, file, TMP)
	after(3000, function() ctx.done("cancel=" .. tostring(answer) .. " ph=" .. phases(events) .. " " .. fileState(file)) end)
end)

case("t16.cancel-300-downloads", function(ctx)
	local ids, events, answers = {}, 0, 0
	for i = 1, 300 do
		ids[i] = network.download(ctx.url("drip", "n=30&ms=200"), "GET", function() events = events + 1 end, "t16.many-" .. i .. ".bin", TMP)
	end
	after(1000, function()
		for _, id in ipairs(ids) do if network.cancel(id) then answers = answers + 1 end end
		local before = events
		after(2000, function() ctx.done("cancel=" .. answers .. " after=" .. (events - before) .. " " .. fileState("t16.many-1.bin")) end)
	end)
end, 60000)

local function failedDownload(name, file)
	case(name, function(ctx)
		network.download(ctx.url("bin"), "GET", function(e)
			if e.phase == "ended" then after(300, function() ctx.done(failure(e) .. " tmp=" .. tempFiles()) end) end
		end, file, TMP)
	end)
end

failedDownload("t16.missing-folder", "missing/t16.bin")

-- The temporary file is removed while the answer comes, so moving it to the target fails.
case("t16.failed-move", function(ctx)
	network.download(ctx.url("drip", "n=5&ms=200"), "GET", function(e)
		if e.phase == "ended" then after(300, function() ctx.done(failure(e) .. " tmp=" .. tempFiles()) end) end
	end, "t16.move.bin", TMP)
	after(500, function()
		for f in lfs.dir(system.pathForFile("", TMP)) do
			if isTemp(f) then os.remove(system.pathForFile(f, TMP)) end
		end
	end)
end)

case("t16.answer-file-no-base", function(ctx)
	local file = "t16.no-base.bin"
	local path = system.pathForFile(file, system.DocumentsDirectory)
	os.remove(path)
	network.request(ctx.url("bin"), "GET", function(e)
		if e.phase ~= "ended" then return end
		local f = io.open(path, "rb")
		local size = f and #f:read("*a")
		if f then f:close() end
		ctx.done(failure(e) .. " documents=" .. tostring(size))
	end, { response = { filename = file } })
end)

case("t16.upload-bundled", function(ctx)
	local list = {}
	network.upload(ctx.url("echo"), "POST", function(e)
		list[#list + 1] = e
		if e.phase == "ended" then ctx.hops(function(h) ctx.done(event(e) .. " ph=" .. phases(list) .. " hops=" .. literal(h)) end) end
	end, "build.settings", "text/plain")
end)

case("t16.body-file-url", function(ctx)
	local path = system.pathForFile("up.bin", TMP):gsub("[^%w%-%._~/]", function(c) return ("%%%02X"):format(c:byte()) end)
	one(ctx, ctx.url("echo"), "POST", { headers = { ["Content-Type"] = "application/octet-stream" }, body = { filename = "file://" .. path } })
end)

simple("t16.number-keys", "echo", "POST", { headers = { "first", ["X-App"] = "1", [3] = "third" }, body = "abc" })
redirect("t16.no-params-redirect", 302, same, "GET")
simple("t16.empty-200", "empty", "GET", nil, "s=200")
download("t16.download-empty-200", "empty", "s=200")

case("t16.status-from-coroutine", function(ctx)
	local first
	coroutine.resume(coroutine.create(function()
		network.setStatusListener("127.0.0.1", function(e) first = first or e end)
	end))
	collectgarbage("collect")
	after(3000, function()
		network.setStatusListener("127.0.0.1", nil)
		ctx.done("fired=" .. tostring(first ~= nil) .. (first and (" address=" .. tostring(first.address) .. " reachable=" .. tostring(first.isReachable)) or ""))
	end)
end)

-- After a first request on the same connection, a body must reach the server once or not at all; sent= counts the copies.
local function lost(name, route, base, first, wait, method, body)
	local params = { progress = "upload", headers = body.headers, body = body.body }
	case(name, function(ctx)
		network.request(base .. "/c/" .. ctx.name .. ".first/" .. first, "GET", function()
			after(wait, function()
				local list, top = {}, 0
				network.request(ctx.url(route, nil, base), method, function(e)
					list[#list + 1] = e
					top = math.max(top, e.bytesTransferred or 0)
					if e.phase ~= "ended" then return end
					after(300, function()
						ctx.hops(function(h)
							local _, sent = h:gsub("/" .. route .. " v", "")
							ctx.done("sent=" .. sent .. " top=" .. top .. " " .. event(e) .. " ph=" .. phases(list) .. " hops=" .. literal(h))
						end)
					end)
				end, params)
			end)
		end)
	end)
end

local ORIGINS = { { "h2", MAIN }, { "h1", H1 }, { "http", CLEAR } }
local BODIES = { { "text", { body = "abc" } },
	{ "file", { headers = { ["Content-Type"] = "application/octet-stream" }, body = { filename = "up.bin", baseDirectory = TMP } } } }
-- Name, route, first action, wait; the unheard close needs a resetting port per origin.
local LOSSES = { { "lose-once", "loseonce", "text", 0 }, { "lose-midway", "losemid", "text", 0 },
	{ "idle-closed", "echo", "idleclose", 2000 }, { "unheard-close", "echo", "text", 1500, UNHEARD or {} } }

for _, o in ipairs(ORIGINS) do
	for _, l in ipairs(LOSSES) do
		local base = l[5] and l[5][o[1]] or not l[5] and o[2]
		for _, method in ipairs({ "POST", "PUT" }) do
			for _, b in ipairs(BODIES) do
				if base then lost("t16." .. l[1] .. "-" .. method:lower() .. "-" .. b[1] .. "." .. o[1], l[2], base, l[3], l[4], method, b[2]) end
			end
		end
	end
end

-- An HTTP/2 server refuses the first copy as not processed: one answer, and progress never above the body.
for _, method in ipairs({ "POST", "PUT" }) do
	for _, b in ipairs(BODIES) do lost("t16.refused-once-" .. method:lower() .. "-" .. b[1] .. ".h2", "refuseonce", MAIN, "text", 0, method, b[2]) end
end

-- The app exits with a download and 20 requests running; run-mac.sh then looks for the download's temporary file.
function exitRunning()
	network.download(MAIN .. "/c/t16.exit-running/drip?n=30&ms=200", "GET", function() end, "t16.exit.bin", TMP)
	for _ = 1, 20 do network.request(MAIN .. "/c/t16.exit-running/delay?ms=5000", "GET", function() end) end
	after(1500, function()
		out("NETSYNC t16.exit-running", tempFiles(), system.pathForFile("", TMP))
		os.exit(0)
	end)
end

-- T15: cancel after system.getInfo in a coroutine; the last case, because what the coroutine changes stays for the process

cancelled("t15.cancel-after-coroutine", "delay", "ms=1500", "GET", { timeout = 10 }, 500, nil, function()
	coroutine.resume(coroutine.create(function() system.getInfo("appName") end))
end)

-- Extra cases: a project may add extra.lua, returning function(case, helpers) --------------------------

local hasExtra, extra = pcall(require, "extra")
if hasExtra and type(extra) == "function" then
	extra(case, { one = one, simple = simple, event = event, literal = literal, value = value, phases = phases, after = after,
		warm = warm, gatedOne = gatedOne, MAIN = MAIN, OTHER = OTHER, CLEAR = CLEAR })
end

-- Phone mode: started by hand, with no computer; GETs to a public HTTP/3 host and two failures, on the screen

local function phone()
	local y, size = 40, math.floor(display.contentWidth / 28)
	local function show(s)
		print("NETPHONE " .. s)
		local t = display.newText({ text = s, x = 0, y = 0, width = display.contentWidth - 20, fontSize = size })
		t.anchorX, t.anchorY, t.x, t.y = 0, 0, 10, y
		y = y + t.height + size / 2
	end
	local urls = {}
	for _ = 1, 8 do urls[#urls + 1] = "https://www.google.com/generate_204" end
	urls[#urls + 1] = "https://no-such-host.invalid/"
	urls[#urls + 1] = "http://www.google.com/generate_204"
	show("network test, phone mode, API " .. tostring(system.getInfo("androidApiLevel")))
	local function get(i)
		local url = urls[i]
		if not url then return show("done") end
		network.request(url, "GET", function(e)
			local status = e.responseHeaders and e.responseHeaders["HTTP-STATUS-LINE"]
			show(i .. " " .. url .. " gate=" .. gateOf(e) .. " " .. (e.isError and ("error " .. tostring(e.response)) or tostring(status)))
			after(500, function() get(i + 1) end)
		end, { debug = true, timeout = 15 })
	end
	get(1)
end

-- Relaunch: run.sh starts the app again with mode=relaunch; it exits while its request runs ------------

if extras.mode == "relaunch" then
	network.request(MAIN .. "/c/t10.relaunch/delay?ms=3000", "GET", function() out("NETSYNC t10.relaunch.event") end)
	sync("t10.relaunch")
	after(300, native.requestExit)
elseif extras.mode == "relaunch-end" then
	cases = {}
	case("t10.relaunch-3", function(ctx)
		network.request(ctx.url("text"), "GET", function(e) ctx.done(event(e)) end)
	end)
	case("t8.http1-origin", http1Origin)
	runFrom(1)
elseif not extras.exit then
	phone()
else
	after(1000, function() runFrom(1) end)
end
