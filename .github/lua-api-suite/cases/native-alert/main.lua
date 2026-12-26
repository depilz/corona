-- native.showAlert's listener, called once with "cancelled" after native.cancelAlert, when the alert is shown from a
-- timer and when it is shown from inside a coroutine: a listener passed from a coroutine is taken from its stack.
local suite = require("harness")

suite.run(function()
	local function showAndCancel(label)
		local calls, event = 0, nil
		local alert = native.showAlert("Title", "Message", { "OK" }, function(e)
			calls, event = calls + 1, e
		end)
		suite.check(label .. ".alert", type(alert))
		native.cancelAlert(alert)
		suite.wait(function(resume)
			timer.performWithDelay(500, resume)
		end)
		suite.check(label .. ".calls", calls)
		suite.check(label .. ".name", event and event.name)
		suite.check(label .. ".action", event and event.action)
	end

	local mainCalls, onMain = 0, nil
	suite.wait(function(resume)
		timer.performWithDelay(1, function()
			local alert = native.showAlert("Title", "Message", { "OK" }, function(e)
				mainCalls, onMain = mainCalls + 1, e
			end)
			native.cancelAlert(alert)
			timer.performWithDelay(500, resume)
		end)
	end)
	suite.check("main.calls", mainCalls)
	suite.check("main.name", onMain and onMain.name)
	suite.check("main.action", onMain and onMain.action)
	showAndCancel("coroutine")
end)
