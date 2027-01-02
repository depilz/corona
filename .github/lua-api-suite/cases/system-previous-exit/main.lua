-- What system.getInfo says about how the app ended the last time on a platform that cannot tell: "unsupported", not nil.
local suite = require("harness")

local function countFields(t)
	local count = 0
	for _ in pairs(t) do
		count = count + 1
	end
	return count
end

suite.run(function()
	local exit = system.getInfo("previousExit")
	suite.check("previousExit.type", type(exit))
	suite.check("previousExit.status", exit.status)
	suite.check("previousExit.fields", countFields(exit))

	local again = system.getInfo("previousExit")
	suite.check("previousExit.again.status", again.status)
	suite.check("previousExit.again.fields", countFields(again))

	suite.check("previousExitTrace", system.getInfo("previousExitTrace"))

	-- This event has no source here, and listening to it does no harm.
	suite.check("exitReport.hasEventSource", Runtime:hasEventSource("exitReport"))
	local function listener() end
	suite.check("exitReport.addAndRemove", (pcall(function()
		Runtime:addEventListener("exitReport", listener)
		Runtime:removeEventListener("exitReport", listener)
	end)))
end)
