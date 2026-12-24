-- What the global collectgarbage returns for its own options ("collectorphans" and "collectlua"), for two of Lua's, that
-- a sweep started in a finalize listener, while any other is running, does nothing, and that an unknown option is still an
-- error.
local suite = require("harness")

suite.run(function()
	local finalized = false
	local rect = display.newRect(0, 0, 10, 10)
	rect:addEventListener("finalize", function()
		finalized = true
	end)
	rect:removeSelf()
	suite.check("removeSelf.finalized", finalized)
	suite.check("collectorphans.afterRemove", collectgarbage("collectorphans"))
	suite.check("collectorphans.finalized", finalized)
	suite.check("collectorphans.noneRemoved", collectgarbage("collectorphans"))

	local nestedCalls = 0
	local nested = display.newRect(0, 0, 10, 10)
	nested:addEventListener("finalize", function()
		nestedCalls = nestedCalls + 1
		collectgarbage("collectorphans")
		collectgarbage("collect")
	end)
	nested:removeSelf()
	collectgarbage("collectorphans")
	suite.check("collectorphans.inFinalize", nestedCalls)

	-- The engine also sweeps by itself, once every 32 drawn frames. display.capture draws a frame on each call.
	local target = display.newRect(20, 20, 10, 10)
	local function drawUntilSweep()
		for _ = 1, 32 do
			display.capture(target):removeSelf()
		end
	end

	local frameSweepCalls = 0
	local waiting = display.newRect(0, 0, 10, 10)
	waiting:addEventListener("finalize", function()
		frameSweepCalls = frameSweepCalls + 1
		collectgarbage("collectorphans")
		collectgarbage("collect")
	end)
	waiting:removeSelf()
	drawUntilSweep()
	suite.check("frameSweep.inFinalize", frameSweepCalls)

	local drawCalls = 0
	local drawing = display.newRect(0, 0, 10, 10)
	drawing:addEventListener("finalize", function()
		drawCalls = drawCalls + 1
		if drawCalls == 1 then
			drawUntilSweep()
		end
	end)
	drawing:removeSelf()
	collectgarbage("collectorphans")
	suite.check("frameSweep.drawnInFinalize", drawCalls)

	suite.check("collect", collectgarbage("collect"))
	suite.check("collectlua", collectgarbage("collectlua"))

	local count = collectgarbage("count")
	suite.check("count.aboveZero", type(count) == "number" and count > 0)

	suite.check("unknownOption.raises", not pcall(collectgarbage, "unknown"))
end)
