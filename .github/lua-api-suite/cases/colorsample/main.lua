-- display.colorSample's listener, called once with the colour under a red rect, when the call is made from a timer
-- and when it is made from inside a coroutine: a listener passed from a coroutine is taken from the coroutine's stack.
local suite = require("harness")

suite.run(function()
	local x, y = display.contentCenterX, display.contentCenterY
	local rect = display.newRect(x, y, 100, 100)
	rect:setFillColor(1, 0, 0)

	local function sample(label)
		local calls, event = 0, nil
		display.colorSample(x, y, function(e)
			calls, event = calls + 1, e
		end)
		suite.check(label .. ".calls", calls)
		suite.check(label .. ".name", event and event.name)
		suite.check(label .. ".x", event and event.x)
		suite.check(label .. ".y", event and event.y)
		suite.check(label .. ".r", event and event.r)
		suite.check(label .. ".g", event and event.g)
		suite.check(label .. ".b", event and event.b)
		suite.check(label .. ".a", event and event.a)
	end

	suite.wait(function(resume)
		timer.performWithDelay(1, function()
			sample("main")
			resume()
		end)
	end)
	sample("coroutine")
end)
