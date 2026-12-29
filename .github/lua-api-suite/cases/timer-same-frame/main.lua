-- What another timer's callback does to a repeating timer R that fired earlier in the same frame: cancel( tag ) stops R,
-- a pause then a resume later makes R wait the time that resume returned, and a pause and a resume at once leave R in the
-- run list once, so it never fires twice in one frame.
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

local function block(ms)
	local stop = system.getTimer() + ms
	while system.getTimer() < stop do end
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

	-- R (100 ms) fires, then L (102 ms) cancels R's tag in the same frame
	local fires, cancelled = 0, false
	local R = timer.performWithDelay(100, function() if cancelled then fires = fires + 1 end end, 0, "r")
	timer.performWithDelay(102, function() timer.cancel("r") cancelled = true end)
	block(110)
	frame(2)
	sleep(450)
	suite.check("cancel_tag.R_fires_after", fires)
	timer.cancel(R)
	sleep(150)

	-- R (300 ms) fires, L (302 ms) pauses it in the same frame, and R is resumed 150 ms later
	for _, how in ipairs({ "handle", "tag" }) do
		local start, times = system.getTimer(), {}
		R = timer.performWithDelay(300, function(e) times[#times + 1] = e.time - start end, 0, "r")
		timer.performWithDelay(302, function() timer.pause(how == "tag" and "r" or R) end)
		block(310)
		frame(2)
		sleep(150)
		local left = timer.resume(R)
		local resumed = system.getTimer() - start
		sleep(800)
		suite.check("pause_" .. how .. ".resume_returns_over_200", left > 200)
		suite.check("pause_" .. how .. ".waited_the_time_left", times[2] - resumed >= left - 1)
		timer.cancel(R)
		sleep(400)
	end

	-- R (100 ms) fires, L (102 ms) pauses and resumes it in the same frame
	for _, act in ipairs({ "pause_resume", "pauseAll_resumeAll" }) do
		local frames, frameCount = {}, 0
		local function tick() frameCount = frameCount + 1 end
		Runtime:addEventListener("enterFrame", tick)
		R = timer.performWithDelay(100, function() frames[frameCount] = (frames[frameCount] or 0) + 1 end, 0)
		timer.performWithDelay(102, function()
			if act == "pause_resume" then
				timer.pause(R)
				timer.resume(R)
			else
				timer.pauseAll()
				timer.resumeAll()
			end
		end)
		block(110)
		frame(2)
		suite.check(act .. ".R_in_run_list", count(timer._runlist, R))
		sleep(940)
		Runtime:removeEventListener("enterFrame", tick)
		local most = 0
		for _, n in pairs(frames) do most = math.max(most, n) end
		suite.check(act .. ".most_fires_in_one_frame", most)
		timer.cancel(R)
		sleep(150)
	end

	-- R pauses and resumes itself in its own listener, on its first fire
	local selfFires = 0
	R = timer.performWithDelay(100, function(e)
		selfFires = selfFires + 1
		if selfFires == 1 then
			timer.pause(e.source)
			timer.resume(e.source)
		end
	end, 0)
	block(110)
	frame(2)
	suite.check("self_pause_resume.fires_in_that_frame", selfFires)
	suite.check("self_pause_resume.R_in_run_list", count(timer._runlist, R))
	timer.cancel(R)
	sleep(150)
end)
