-- The completion listeners of media.newEventSound, media.playEventSound, media.playSound and media.playVideo, each called once
-- when the call comes from a timer (main), from coroutine.wrap and from coroutine.resume. The sound and the video are silent.
-- The listener collects garbage: a sound that nothing references any more must live until its listener was called.
local suite = require("harness")

media.setSoundVolume(0)

local order = { "main", "wrap", "resume" }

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

-- Starts call(listener) from a timer and returns the table that counts the listener's calls.
local function start(from, call, onCall)
	local heard = { calls = 0 }
	timer.performWithDelay(1, function()
		callers[from](function()
			call(function(event)
				heard.calls, heard.name = heard.calls + 1, event.name
				collectgarbage()
				if onCall then
					timer.performWithDelay(100, onCall)
				end
			end)
		end)
	end)
	return heard
end

local function check(label, heard)
	suite.check(label .. ".calls", heard.calls)
	suite.check(label .. ".name", heard.name)
end

suite.run(function()
	-- Each event sound has its own listener, so these play together.
	local new, play = {}, {}
	for _, from in ipairs(order) do
		new[from] = start(from, function(listener)
			media.playEventSound(media.newEventSound("silent.wav", listener))
		end)
		play[from] = start(from, function(listener)
			media.playEventSound(media.newEventSound("silent.wav"), listener)
		end)
	end
	suite.wait(function(resume)
		timer.performWithDelay(3000, resume)
	end)
	for _, from in ipairs(order) do
		check("newEventSound." .. from, new[from])
		check("playEventSound." .. from, play[from])
	end

	-- An event sound that its own listener plays again and then drops must live until its second end.
	local again = { calls = 0 }
	suite.wait(function(resume)
		timer.performWithDelay(1, function()
			local sound
			sound = media.newEventSound("silent.wav", function()
				media.playEventSound(sound, function(event)
					again.calls, again.name = again.calls + 1, event.name
				end)
				sound = nil
				collectgarbage()
			end)
			media.playEventSound(sound)
		end)
		timer.performWithDelay(4000, resume)
	end)
	check("playEventSound.again", again)

	-- media.playSound and media.playVideo have one player each: one at a time.
	local function one(label, call)
		for _, from in ipairs(order) do
			local heard
			suite.wait(function(resume)
				heard = start(from, call, resume)
				timer.performWithDelay(3000, resume)
			end)
			check(label .. "." .. from, heard)
		end
	end
	one("playSound", function(listener)
		media.playSound("silent.wav", listener)
	end)
	one("playVideo", function(listener)
		media.playVideo("silent.mp4", false, listener)
	end)
end)
