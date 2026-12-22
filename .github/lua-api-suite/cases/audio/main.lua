-- Channel counts, reserveChannels, the duration of tone.wav (0.5 s, 8 kHz mono) and a play to its end. The harness
-- sets the master volume to 0 first, so nothing is heard.
local suite = require("harness")

suite.run(function()
	local sound = audio.loadSound("tone.wav")
	suite.check("loadSound.loaded", sound ~= nil)
	suite.check("getDuration", audio.getDuration(sound))
	suite.check("getVolume", audio.getVolume())
	suite.check("totalChannels", audio.totalChannels)
	suite.check("freeChannels", audio.freeChannels)
	suite.check("reservedChannels", audio.reservedChannels)
	suite.check("reserveChannels", audio.reserveChannels(2))
	suite.check("reserveChannels.reservedChannels", audio.reservedChannels)
	suite.check("reserveChannels.freeChannels", audio.freeChannels)

	local channel, completed
	suite.wait(function(resume)
		channel = audio.play(sound, {
			onComplete = function(event)
				completed = event.completed
				resume()
			end,
		})
	end)
	suite.check("play.channel", channel)
	suite.check("play.completed", completed)
	suite.wait(function(resume)
		timer.performWithDelay(50, resume)
	end)
	suite.check("play.freeChannels", audio.freeChannels)
	audio.dispose(sound)
end)
