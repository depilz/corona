-- The completion listeners of media.playSound, audio2.play and media.playVideo, each called once when the call comes from a
-- timer (main), from coroutine.wrap and from coroutine.resume. Android only: audio2 exists only there. Nothing compares a golden
-- there, so the case raises an error on a missing call or a second one within 100 ms. The sound and the video are silent.
local suite = require("harness")

media.setSoundVolume(0)

local sound = audio2.loadSound("silent.wav")

local callers = {
	main = function(call)
		call()
	end,
	wrap = function(call)
		coroutine.wrap(call)()
	end,
	resume = function(call)
		assert(coroutine.resume(coroutine.create(call)))
	end,
}

local calls = {
	{ "media.playSound", function(listener)
		media.playSound("silent.wav", listener)
	end },
	{ "audio2.play", function(listener)
		audio2.play(sound, { onComplete = listener })
	end },
	{ "media.playVideo", function(listener)
		media.playVideo("silent.mp4", false, listener)
	end },
}

suite.run(function()
	-- audio2 decodes the sound on another thread.
	suite.wait(function(resume)
		timer.performWithDelay(1000, resume)
	end)
	local failed = {}
	for _, call in ipairs(calls) do
		for _, from in ipairs({ "main", "wrap", "resume" }) do
			local count = 0
			suite.wait(function(resume)
				timer.performWithDelay(1, function()
					callers[from](function()
						call[2](function()
							count = count + 1
							timer.performWithDelay(100, resume)
						end)
					end)
				end)
				timer.performWithDelay(4000, resume)
			end)
			suite.info(call[1] .. " " .. from .. " calls=" .. count)
			if count ~= 1 then
				failed[#failed + 1] = call[1] .. " " .. from
			end
		end
	end
	if #failed > 0 then
		error("not called once: " .. table.concat(failed, ", "))
	end
end)
