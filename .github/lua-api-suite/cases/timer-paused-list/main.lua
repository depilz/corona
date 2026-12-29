-- A timer that is cancelled or over leaves timer._pausedTimers, so its handle and its listener are freed: after a pause
-- and a cancel, after a cancel and pauseAll(), and after a pause in its last callback. Weak tables tell whether they were
-- freed.
local suite = require("harness")

local function frame()
	suite.wait(function(resume)
		local function f()
			Runtime:removeEventListener("enterFrame", f)
			resume()
		end
		Runtime:addEventListener("enterFrame", f)
	end)
end

local function sleep(ms)
	local stop = system.getTimer() + ms
	repeat frame() until system.getTimer() >= stop
end

local function gc()
	for _ = 1, 4 do collectgarbage("collect") end
end

suite.run(function()
	frame()
	local function trial(name, iterations, stop, last)
		local alive = setmetatable({}, { __mode = "v" })
		local function make()
			local payload = {}
			alive.payload = payload
			alive.handle = timer.performWithDelay(100, function(event)
				payload.fired = true
				if last then last(event) end
			end, iterations, "t")
			if stop then stop(alive.handle) end
		end
		make()
		sleep(400)
		gc()
		suite.check(name .. ".listener_kept", alive.payload ~= nil)
		suite.check(name .. ".handle_kept", alive.handle ~= nil)
		suite.check(name .. ".paused_list", #timer._pausedTimers)
		-- the next trial starts from an empty list
		for i = #timer._pausedTimers, 1, -1 do timer._pausedTimers[i] = nil end
	end
	trial("control_cancel_running", 1, function(h) timer.cancel(h) end)
	trial("pause_then_cancel_handle", 1, function(h) timer.pause(h) timer.cancel(h) end)
	trial("pause_then_cancel_tag", 1, function(h) timer.pause(h) timer.cancel("t") end)
	trial("pauseAll_then_cancelAll", 1, function() timer.pauseAll() timer.cancelAll() end)
	trial("cancel_then_pauseAll", 1, function(h) timer.cancel(h) timer.pauseAll() end)
	trial("one_shot_pauses_itself", 1, nil, function(e) timer.pause(e.source) end)
	trial("last_of_2_iterations_pauses_itself", 2, nil, function(e) if e.count == 2 then timer.pause(e.source) end end)
end)
