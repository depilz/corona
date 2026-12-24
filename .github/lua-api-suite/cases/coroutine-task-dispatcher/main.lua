-- A Java plugin that makes a CoronaRuntimeTaskDispatcher from the LuaState it is given must reach the runtime with it,
-- also after a coroutine called system.getInfo, and both from a coroutine (suite.run's body is one) and from the main
-- Lua thread. A listener that is not called ends the case with an error.
--
-- android/ holds the plugin's Java source. The app that runs this case must be built with it: copy
-- android/plugin/ into platform/android/app/src/main/java/ before building.
local suite = require("harness")
local dispatchtest = require("plugin.dispatchtest")

local function waitForListener(name, startSend)
	suite.wait(function(resume)
		local timeout = timer.performWithDelay(5000, function()
			error(name .. ": the plugin's listener was not called")
		end)
		startSend(function()
			timer.cancel(timeout)
			resume()
		end)
	end)
	suite.check(name, "called")
end

local function sendFromMain(listener)
	timer.performWithDelay(1, function() dispatchtest.send(listener) end)
end

suite.run(function()
	waitForListener("before.coroutine", dispatchtest.send)

	system.getInfo("appVersionString") -- answered in Java

	waitForListener("after.coroutine", dispatchtest.send)
	waitForListener("after.main", sendFromMain)
end)
