-- Calls display.captureScreen() and display.captureBounds() alternately, one per timer tick, so every capture is
-- followed by a real screen flush. Prints "DONE <count>" after the last one, then exits.
local CAPTURES = 200

display.newRect(display.contentCenterX, display.contentCenterY, 120, 120):setFillColor(0.9, 0.4, 0.1)
local mark = display.newCircle(40, 40, 20)
local count = 0

local function capture()
	count = count + 1
	mark.x = 20 + (count * 7) % 280
	local shot
	if count % 2 == 1 then
		shot = display.captureScreen()
	else
		shot = display.captureBounds({ xMin = 10, yMin = 10, xMax = 200, yMax = 200 })
	end
	if shot then
		shot:removeSelf()
	end
	if count == CAPTURES then
		print("DONE " .. CAPTURES)
		io.stdout:flush()
		timer.performWithDelay(200, function() os.exit(0) end)
	end
end

timer.performWithDelay(20, capture, CAPTURES)
