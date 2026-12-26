-- An alert shown from another alert's listener gets its own answer, and one native.cancelAlert sends one answer.
-- A is shown from a timer, so its listener is taken from the main stack. Cancelling A runs A's listener, which shows
-- B; B must hear nothing until it is cancelled, then "cancelled" once. Android only, where the answers pass through
-- Android's alert code; nothing compares a golden there, so the case raises an error on a missing or a double answer.
local suite = require("harness")

local function sleep(ms)
	suite.wait(function(resume)
		timer.performWithDelay(ms, resume)
	end)
end

local function expect(label, heard, action)
	local text = table.concat(heard, ",")
	suite.info(label .. " heard: " .. (text == "" and "nothing" or text))
	local want = action or ""
	if text ~= want then
		error(label .. " heard " .. (text == "" and "nothing" or text) .. ", expected " .. (action or "nothing"), 2)
	end
end

suite.run(function()
	local heardA, heardB = {}, {}
	local alertA, alertB
	suite.wait(function(resume)
		timer.performWithDelay(1, function()
			alertA = native.showAlert("A", "First alert", { "OK" }, function(event)
				heardA[#heardA + 1] = event.action
				alertB = native.showAlert("B", "Shown from A's listener", { "OK" }, function(e)
					heardB[#heardB + 1] = e.action
				end)
			end)
			resume()
		end)
	end)

	-- native.cancelAlert does nothing until the dialog is on screen.
	sleep(1000)
	native.cancelAlert(alertA)
	sleep(1000)
	expect("A", heardA, "cancelled")
	expect("B", heardB, nil)
	if not alertB then
		error("A's listener did not show B")
	end

	native.cancelAlert(alertB)
	sleep(1000)
	expect("B", heardB, "cancelled")
	expect("A", heardA, "cancelled")
end)
