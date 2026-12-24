-- What the global collectgarbage returns for its own options ("collectorphans" and "collectlua"), for two of Lua's, and
-- that an unknown option is still an error.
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
	suite.check("collect", collectgarbage("collect"))
	suite.check("collectlua", collectgarbage("collectlua"))

	local count = collectgarbage("count")
	suite.check("count.aboveZero", type(count) == "number" and count > 0)

	suite.check("unknownOption.raises", not pcall(collectgarbage, "unknown"))
end)
