-- With application.content.errorCollectInterval set, an error in a listener forces the engine's full collect only when
-- that many milliseconds have passed since the last one. The first error always collects, an error in a timer listener
-- and one in a network listener share the interval, and an error after the interval collects again.
local suite = require("harness")

local INTERVAL_SECONDS = 5 -- config.lua's errorCollectInterval

local weak = setmetatable({}, { __mode = "v" })

-- Leaves a table held only by the weak-valued table: only a full collect removes it while the collector is stopped.
local function putEntry()
	weak.entry = {}
end

local function entryStays()
	return weak.entry ~= nil
end

local function waitFrames()
	suite.wait(function(resume)
		timer.performWithDelay(50, resume)
	end)
end

-- The errors are tables because the harness ends the case on an error that has a message.
local function timerListenerError()
	suite.wait(function(resume)
		timer.performWithDelay(50, resume)
		timer.performWithDelay(1, function()
			error({})
		end)
	end)
end

local function networkListenerError()
	suite.wait(function(resume)
		network.request(suite.server .. "fixture.txt", "GET", function()
			timer.performWithDelay(50, resume)
			error({})
		end)
	end)
end

suite.run(function()
	collectgarbage("stop") -- so that only the engine's collects after an error remove the entry

	putEntry()
	waitFrames()
	suite.check("noError.entryStays", entryStays())

	timerListenerError()
	local firstCollect = system.getTimer()
	suite.check("firstError.entryFreed", not entryStays())

	collectgarbage("stop") -- a full collect starts the collector again
	putEntry()
	networkListenerError()
	suite.check("secondErrorWithinInterval.entryStays", entryStays())

	local wait = INTERVAL_SECONDS * 1000 + 500 - (system.getTimer() - firstCollect)
	suite.wait(function(resume)
		timer.performWithDelay(math.max(wait, 1), resume)
	end)
	suite.check("beforeThirdError.entryStays", entryStays())
	networkListenerError()
	suite.check("thirdErrorAfterInterval.entryFreed", not entryStays())

	collectgarbage("restart")
end)
