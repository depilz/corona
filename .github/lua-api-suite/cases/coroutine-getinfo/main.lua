-- system.getInfo called from a coroutine must not take Java references that stay until Lua's garbage collector runs.
-- Android ends an app that holds 51,200 of them. At 20 per call, about 2,540 calls within one collection cycle do that,
-- so this case makes 10,000 calls while a live Lua heap of about 16 MB keeps the collector from finishing a cycle early.
-- It must reach its end.
local suite = require("harness")

local KEY = "appVersionString" -- answered in Java
local CALLS = 10000

local expected = system.getInfo(KEY)

local function makeBallast()
	local ballast = {}
	for i = 1, 16 * 1024 do
		ballast[i] = string.rep("x", 1000) .. i
	end
	return ballast
end

local function countWrongValues()
	local wrong = 0
	for _ = 1, CALLS do
		if system.getInfo(KEY) ~= expected then
			wrong = wrong + 1
		end
	end
	return wrong
end

suite.run(function()
	local ballast = makeBallast()
	collectgarbage("collect")
	suite.info(string.format("Lua heap before the calls: %d KB", collectgarbage("count")))

	suite.check("coroutine.wrongValues", coroutine.wrap(countWrongValues)())
	suite.check("ballast.strings", #ballast)

	-- The main Lua thread must still get its own values after the coroutine's calls.
	local wrongOnMain
	suite.wait(function(resume)
		timer.performWithDelay(1, function()
			wrongOnMain = system.getInfo(KEY) ~= expected
			resume()
		end)
	end)
	suite.check("main.wrongValue", wrongOnMain)
end)
