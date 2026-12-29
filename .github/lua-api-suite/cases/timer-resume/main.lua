-- Resuming a paused timer takes that timer out of timer._pausedTimers, not another one: resumeAll() resumes every paused
-- timer, and a timer left paused after another one was resumed still answers to resumeAll() and to cancel( tag ).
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

-- blocks ms, then lets the timers that fell due run
local function go(ms)
	local stop = system.getTimer() + ms
	while system.getTimer() < stop do end
	frame(2)
end

local fired = {}
local function log(name)
	return function() fired[#fired + 1] = name end
end
local function text()
	local t = #fired == 0 and "-" or table.concat(fired, " ")
	fired = {}
	return t
end

suite.run(function()
	frame()
	for n = 2, 3 do
		local names = { "A", "B", "C" }
		for i = 1, n do
			timer.pause(timer.performWithDelay(40 + i, log(names[i])))
		end
		timer.resumeAll()
		go(60)
		suite.check(n .. "_paused.fired_after_resumeAll", text())
		suite.check(n .. "_paused.paused_list_after_resumeAll", #timer._pausedTimers)
		for i = #timer._pausedTimers, 1, -1 do timer._pausedTimers[i] = nil end
	end

	local P = timer.performWithDelay(40, log("P"), "p")
	local Q = timer.performWithDelay(41, log("Q"), "q")
	timer.pause(P)
	timer.pause(Q)
	timer.resume(Q)
	suite.check("resume_Q.P_in_paused_list", #timer._pausedTimers == 1 and timer._pausedTimers[1] == P)
	go(60)
	suite.check("resume_Q.fired", text())
	timer.resumeAll()
	go(60)
	suite.check("resume_Q.fired_after_resumeAll", text())
	for i = #timer._pausedTimers, 1, -1 do timer._pausedTimers[i] = nil end

	P = timer.performWithDelay(40, log("P"), "p")
	Q = timer.performWithDelay(41, log("Q"), "q")
	timer.pause(P)
	timer.pause(Q)
	timer.resume(Q)
	timer.cancel("p")
	suite.check("cancel_tag.P_cancelled", P._cancelled == true)
	suite.check("cancel_tag.resume_P_returns_0", timer.resume(P) == 0)
	go(60)
	suite.check("cancel_tag.fired", text())
end)
