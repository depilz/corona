-- debug.sethook on coroutines: the hook must not stay in memory once its coroutine is gone (lua.org's bug 5.2.0,
-- "Memory hoarding when creating Lua hooks for coroutines"), and hooks must keep working on live coroutines.
local suite = require("harness")

local function collect()
	collectgarbage()
	collectgarbage()
	return collectgarbage("count")
end

local function hookDeadCoroutines(count)
	for _ = 1, count do
		local values = {}
		for i = 1, 1000 do
			values[i] = i
		end
		debug.sethook(coroutine.create(function() end), function()
			return values
		end, "l")
	end
end

suite.run(function()
	local calls = 0
	local function hook()
		calls = calls + 1
	end
	local live = coroutine.create(function()
		for _ = 1, 3 do
			coroutine.yield()
		end
	end)
	debug.sethook(live, hook, "l")

	local before = collect()
	hookDeadCoroutines(100)
	local kept = collect() - before
	suite.info("KB kept: " .. kept)
	suite.check("memoryIsBack", kept < 100)

	local function check(name, ...)
		local gotHook, gotMask, gotCount = debug.gethook(...)
		suite.check(name .. ".hook", gotHook == hook)
		suite.check(name .. ".mask", gotMask)
		suite.check(name .. ".count", gotCount)
	end
	check("live", live)
	coroutine.resume(live)
	suite.check("live.fires", calls > 0)

	debug.sethook(live)
	calls = 0
	coroutine.resume(live)
	suite.check("removed.hasHook", debug.gethook(live) ~= nil)
	suite.check("removed.fires", calls > 0)

	-- Nothing but debug.sethook keeps this hook, and a collection must not take it from a live coroutine.
	local onlyHook = coroutine.create(function()
		tostring(1)
	end)
	debug.sethook(onlyHook, function()
		calls = calls + 1
	end, "l")
	collect()
	calls = 0
	coroutine.resume(onlyHook)
	suite.check("onlyHook.fires", calls > 0)

	-- From inside the coroutine, with no thread argument, and seen from outside.
	local inside = coroutine.create(function()
		debug.sethook(hook, "c", 7)
		coroutine.yield((debug.gethook()) == hook)
		tostring(1)
	end)
	suite.check("inside.sameHook", select(2, coroutine.resume(inside)))
	check("inside", inside)
	calls = 0
	coroutine.resume(inside)
	suite.check("inside.fires", calls > 0)

	-- A coroutine that ended with an error has no free stack slot.
	local failed = coroutine.create(function()
		error("failed")
	end)
	coroutine.resume(failed)
	debug.sethook(failed, hook, "r")
	check("failed", failed)
	suite.check("failed.status", coroutine.status(failed))

	suite.check("other.hasHook", debug.gethook(coroutine.create(function() end)) ~= nil)

	-- A timer's listener runs in the app's main thread, which is not a coroutine.
	calls = 0
	suite.wait(function(resume)
		timer.performWithDelay(1, function()
			debug.sethook(hook, "c")
			tostring(1)
			check("mainThread")
			debug.sethook()
			resume()
		end)
	end)
	suite.check("mainThread.fires", calls > 0)
end)
