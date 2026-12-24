-- A finalizer that gets an object of the wrong type, or that raises, must not end the app: neither in the full collect
-- the engine runs after an error in a listener, nor in one the app runs itself.
local suite = require("harness")

local registry = debug.getregistry()

-- Leaves a font as garbage whose finalizer no longer finds its own type. Returns a function that puts the type back.
local function dropFontOfWrongType()
	local font = native.newFont(native.systemFont, 12)
	local fontType = registry["native.Font"]
	registry["native.Font"] = {}
	return function()
		registry["native.Font"] = fontType
	end
end

-- Runs drop in a timer listener that then raises, and waits a few frames. The error is a table because the harness ends
-- the case on an error that has a message.
local function collectAfterListenerError(drop)
	local result
	suite.wait(function(resume)
		timer.performWithDelay(50, resume)
		timer.performWithDelay(1, function()
			result = drop()
			error({})
		end)
	end)
	return result
end

suite.run(function()
	collectgarbage("stop") -- so that only the full collects below run the finalizers
	suite.check("fontType", type(registry["native.Font"]))

	local restoreFontType = collectAfterListenerError(dropFontOfWrongType)
	restoreFontType()
	suite.check("wrongType.appRuns", true)

	local finalizerRan = false
	collectAfterListenerError(function()
		getmetatable(newproxy(true)).__gc = function()
			finalizerRan = true
			error("raised by a finalizer")
		end
	end)
	suite.check("raisingFinalizer.ran", finalizerRan)
	suite.check("raisingFinalizer.appRuns", true)

	restoreFontType = dropFontOfWrongType()
	suite.check("wrongType.collectReturns", (pcall(collectgarbage, "collect")))
	restoreFontType()

	collectgarbage("restart")
end)
