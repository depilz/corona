-- A Java plugin function that throws must raise a Lua error that carries the Java message and stack trace, also when
-- it is called from a coroutine (suite.run's body is one), and leave the plugin and the engine usable.
--
-- android/ holds the plugin's Java source. The app that runs this case must be built with it: copy
-- android/plugin/ into platform/android/app/src/main/java/ before building.
local suite = require("harness")
local throwtest = require("plugin.throwtest")

local function checkThrow(name, message)
	local ok, err = pcall(throwtest.throwNow, message)
	err = tostring(err)
	suite.check(name .. ".ok", ok)
	suite.check(name .. ".hasMessage", err:find(message, 1, true) ~= nil)
	suite.check(name .. ".hasStackTrace", err:find("Java Stack Trace", 1, true) ~= nil)
end

suite.run(function()
	checkThrow("first", "the plugin failed")
	checkThrow("format", "100% done: %s %d %n")

	-- The next frame calls Java again. A Java exception left pending would end the app there.
	suite.wait(function(resume) timer.performWithDelay(100, resume) end)
	suite.check("afterwards.insets", select("#", display.getSafeAreaInsets()))
	checkThrow("again", "the plugin failed again")
end)
