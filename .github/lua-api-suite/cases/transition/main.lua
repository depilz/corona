-- transition.to final values at onComplete, the listener counts, and what cancel, pause and resume do. How many
-- frames a transition takes depends on the frame rate, so the case never checks it.
local suite = require("harness")

local function sleep(ms)
	suite.wait(function(resume)
		timer.performWithDelay(ms, resume)
	end)
end

suite.run(function()
	local rect = display.newRect(0, 0, 10, 10)
	suite.wait(function(resume)
		transition.to(rect, { x = 123.456, time = 100, transition = easing.outQuad, onComplete = resume })
	end)
	-- x is stored as a float and alpha as a byte, so neither reads back the exact target.
	suite.check("to.x", rect.x)
	suite.wait(function(resume)
		transition.to(rect, { alpha = 0.25, time = 100, onComplete = resume })
	end)
	suite.check("to.alpha", rect.alpha)

	local completes, repeats = 0, 0
	suite.wait(function(resume)
		transition.to(rect, {
			y = 40,
			time = 50,
			iterations = 3,
			onRepeat = function()
				repeats = repeats + 1
			end,
			onComplete = function()
				completes = completes + 1
				resume()
			end,
		})
	end)
	sleep(100)
	suite.check("iterations3.onComplete", completes)
	suite.check("iterations3.onRepeat", repeats)
	suite.check("iterations3.y", rect.y)

	local cancelRect = display.newRect(0, 0, 10, 10)
	local cancels, cancelCompletes = 0, 0
	local cancelled = transition.to(cancelRect, {
		x = 200,
		time = 1000,
		onCancel = function()
			cancels = cancels + 1
		end,
		onComplete = function()
			cancelCompletes = cancelCompletes + 1
		end,
	})
	transition.cancel(cancelled)
	sleep(100)
	suite.check("cancel.x", cancelRect.x)
	suite.check("cancel.onCancel", cancels)
	suite.check("cancel.onComplete", cancelCompletes)

	local pauseRect = display.newRect(0, 0, 10, 10)
	local pauses, resumes, pauseCompleted, onPauseComplete = 0, 0, false, nil
	local paused = transition.to(pauseRect, {
		x = 50,
		time = 100,
		onPause = function()
			pauses = pauses + 1
		end,
		onResume = function()
			resumes = resumes + 1
		end,
		onComplete = function()
			pauseCompleted = true
			if onPauseComplete then
				onPauseComplete()
			end
		end,
	})
	transition.pause(paused)
	sleep(200)
	suite.check("pause.completed", pauseCompleted)
	suite.check("pause.onPause", pauses)
	transition.resume(paused)
	suite.wait(function(resume)
		onPauseComplete = resume
	end)
	suite.check("resume.x", pauseRect.x)
	suite.check("resume.onResume", resumes)
end)
