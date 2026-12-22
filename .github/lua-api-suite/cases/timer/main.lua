-- timer.performWithDelay fire counts and order, and what pause, resume and cancel do. Timers fire on frames, so the
-- case never checks a time or a frame number, only counts, order and whether a timer fired.
local suite = require("harness")

local function sleep(ms)
	suite.wait(function(resume)
		timer.performWithDelay(ms, resume)
	end)
end

local function inRange(value, max)
	return type(value) == "number" and value > 0 and value <= max
end

suite.run(function()
	local fired = 0
	suite.wait(function(resume)
		timer.performWithDelay(0, function()
			fired = fired + 1
			resume()
		end)
	end)
	sleep(50)
	suite.check("delay0.fired", fired)

	local counts = {}
	suite.wait(function(resume)
		timer.performWithDelay(1, function(event)
			counts[#counts + 1] = event.count
			if event.count == 5 then
				resume()
			end
		end, 5)
	end)
	sleep(50)
	suite.check("iterations5.counts", table.concat(counts, ","))

	local loops = 0
	suite.wait(function(resume)
		timer.performWithDelay(1, function(event)
			loops = loops + 1
			if loops == 3 then
				timer.cancel(event.source)
				resume()
			end
		end, 0)
	end)
	sleep(50)
	suite.check("iterations0.cancelAt3.fired", loops)

	local order = {}
	suite.wait(function(resume)
		local function mark(label)
			return function()
				order[#order + 1] = label
				if #order == 4 then
					resume()
				end
			end
		end
		-- Timers with the same delay are left out: their order depends on whether the clock moved between the calls.
		timer.performWithDelay(40, mark("delay40"))
		timer.performWithDelay(0, mark("delay0"))
		timer.performWithDelay(20, mark("delay20"))
		timer.performWithDelay(10, mark("delay10"))
	end)
	suite.check("order", table.concat(order, ","))

	local pausedFired, onPausedFire = false, nil
	local paused = timer.performWithDelay(30, function()
		pausedFired = true
		if onPausedFire then
			onPausedFire()
		end
	end)
	suite.check("pause.leftInRange", inRange(timer.pause(paused), 30))
	suite.check("pause.again", timer.pause(paused))
	sleep(100)
	suite.check("pause.firedWhilePaused", pausedFired)
	suite.check("resume.leftInRange", inRange(timer.resume(paused), 30))
	suite.check("resume.again", timer.resume(paused))
	suite.wait(function(resume)
		onPausedFire = resume
	end)
	suite.check("resume.fired", pausedFired)

	local cancelledFired = false
	local cancelled = timer.performWithDelay(20, function()
		cancelledFired = true
	end, 4)
	local left, iterations = timer.cancel(cancelled)
	suite.check("cancel.leftInRange", inRange(left, 20))
	suite.check("cancel.iterationsLeft", iterations)
	sleep(100)
	suite.check("cancel.fired", cancelledFired)
	suite.check("cancel.resume", timer.resume(cancelled))
end)
