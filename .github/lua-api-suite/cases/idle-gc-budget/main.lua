-- With application.content.idleGcBudget set, the engine runs collector steps after each frame, also when the app
-- stopped the collector, so garbage goes without any collect call. After a cycle that its steps ended, it rests until
-- the heap has grown by a quarter.
local suite = require("harness")

local WAIT_MS = 10000 -- the longest wait for an entry to go

local weak = setmetatable({}, { __mode = "v" })

-- Leaves a table held only by the weak-valued table: while the app has the collector stopped, only the engine's
-- steps remove it.
local function putEntry()
	weak.entry = {}
end

local function entryStays()
	return weak.entry ~= nil
end

-- Small tables, garbage at once, until the heap has grown by half and by at least 4 MB: that ends the rest.
local function makeGarbage()
	local startKB = collectgarbage("count")
	local targetKB = math.max(startKB * 1.5, startKB + 4096)
	repeat
		local _ = { 1, 2, 3, 4 }
	until collectgarbage("count") > targetKB
end

local function waitMs(ms)
	suite.wait(function(resume)
		timer.performWithDelay(ms, resume)
	end)
end

-- Waits frame by frame until the entry has gone, or WAIT_MS.
local function waitForEntryToGo()
	suite.wait(function(resume)
		local deadline = system.getTimer() + WAIT_MS
		local function onFrame()
			if not entryStays() or system.getTimer() > deadline then
				Runtime:removeEventListener("enterFrame", onFrame)
				resume()
			end
		end
		Runtime:addEventListener("enterFrame", onFrame)
	end)
end

suite.run(function()
	waitMs(1000) -- the engine's steps end a cycle on the start-up heap, and rest

	collectgarbage("stop")
	putEntry()
	makeGarbage()
	suite.check("garbage.entryStaysInItsFrame", entryStays())
	waitForEntryToGo()
	suite.check("garbage.entryFreedByIdleSteps", not entryStays())

	collectgarbage("stop") -- a step starts the collector again
	putEntry()
	waitMs(1000)
	suite.check("rest.entryStays", entryStays())

	collectgarbage("stop") -- again: the last steps of the first cycle may have started it, and garbage would never pile up
	makeGarbage()
	waitForEntryToGo()
	suite.check("afterRest.entryFreedByIdleSteps", not entryStays())

	collectgarbage("restart")
end)
