-- pauseAll() between two frames, just after a repeating timer R fired: R is paused once, a second pauseAll() leaves it
-- alone and keeps its time left, and resumeAll() empties timer._pausedTimers.
local suite = require("harness")

local function frame(n)
	for _ = 1, n or 1 do
		suite.wait(function(resume)
			local function f()
				Runtime:removeEventListener("enterFrame", f)
				resume()
			end
			Runtime:addEventListener("enterFrame", f)
		end)
	end
end

local function sleep(ms)
	local stop = system.getTimer() + ms
	repeat frame() until system.getTimer() >= stop
end

local function count(list, value)
	local n = 0
	for _, v in ipairs(list) do if v == value then n = n + 1 end end
	return n
end

suite.run(function()
	frame()
	local fires = {}
	local R = timer.performWithDelay(300, function(e) fires[#fires + 1] = e.time end, 0)
	local stop = system.getTimer() + 315
	while system.getTimer() < stop do end
	frame(2)
	timer.pauseAll()
	local left = R._time - R._pauseTime
	suite.check("first_pauseAll.R_in_paused_list", count(timer._pausedTimers, R))
	sleep(350)
	timer.pauseAll()
	suite.check("second_pauseAll.R_in_paused_list", count(timer._pausedTimers, R))
	suite.check("fires_before_resumeAll", #fires)
	local resumed = system.getTimer()
	timer.resumeAll()
	suite.check("resumeAll.R_in_run_list", count(timer._runlist, R))
	suite.check("resumeAll.paused_list", #timer._pausedTimers)
	sleep(400)
	-- R waits the time it had left at the first pauseAll(), not at the second
	suite.check("resumeAll.left_over_200", left > 200)
	suite.check("resumeAll.waited_its_time_left", fires[2] ~= nil and fires[2] - resumed >= left - 1)
	timer.cancel(R)
	sleep(150)
	suite.check("cancel.R_in_paused_list", count(timer._pausedTimers, R))
end)
