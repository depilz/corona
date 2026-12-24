-- A notification scheduled with system.scheduleNotification must reach the app as a "notification" event that carries
-- the custom value it was scheduled with. The returned object is not checked: Lua gets one also when nothing was
-- scheduled. The app that runs this case needs no permission: the event comes also when the notification is not shown.
local suite = require("harness")

local DELAY_SECONDS = 3
-- Below the 30 s a case has, so that a notification that never comes ends the case with an error.
local LIMIT_MS = 20000

suite.run(function()
	-- The engine posts a notification left by an earlier run again: only this run's counts.
	local run = os.time()
	local received
	local notification
	suite.wait(function(resume)
		Runtime:addEventListener("notification", function(event)
			if event.custom and event.custom.run == run then
				received = event
				resume()
			end
		end)
		timer.performWithDelay(LIMIT_MS, function()
			if not received then
				error("no notification event after " .. LIMIT_MS .. " ms")
			end
		end)
		notification = system.scheduleNotification(DELAY_SECONDS, {
			alert = "scheduled by the suite",
			custom = { run = run, text = "a custom value" },
		})
	end)
	suite.check("event.type", received.type)
	suite.check("event.alert", received.alert)
	suite.check("event.applicationState", received.applicationState)
	suite.check("event.custom.text", received.custom.text)

	system.cancelNotification(notification)
end)
