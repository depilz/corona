-- unpack with ranges of more elements than an int can count, and with ranges that end at the largest int. A range
-- that is too long must raise an error. Without the fix the compiler drops the check for it, and the call writes past
-- the end of the Lua stack (lua.org's bug 5.2.3-1).
local suite = require("harness")

local MIN_INT, MAX_INT = -2147483648, 2147483647

local function raisesTooMany(first, last)
	local ok, message = pcall(unpack, {}, first, last)
	return not ok and message:find("too many results to unpack", 1, true) ~= nil
end

suite.run(function()
	suite.check("tooMany.zeroToMax", raisesTooMany(0, MAX_INT))
	suite.check("tooMany.minToMax", raisesTooMany(MIN_INT, MAX_INT))
	suite.check("tooMany.minToMinusOne", raisesTooMany(MIN_INT, -1))
	suite.check("tooMany.oneToMax", raisesTooMany(1, MAX_INT))

	suite.check("default", table.concat({ unpack({ "a", "b", "c" }) }, ","))
	suite.check("range", table.concat({ unpack({ "a", "b", "c", "d" }, 2, 3) }, ","))
	suite.check("aroundZero", table.concat({ unpack({ [-1] = "a", [0] = "b", [1] = "c" }, -1, 1) }, ","))
	suite.check("empty.count", select("#", unpack({ "a" }, 2, 1)))
	suite.check("long.count", select("#", unpack({}, 1, 7000)))

	local top = { [MAX_INT - 1] = "a", [MAX_INT] = "b" }
	suite.check("endsAtMax", table.concat({ unpack(top, MAX_INT - 1, MAX_INT) }, ","))
	suite.check("onlyMax", table.concat({ unpack(top, MAX_INT, MAX_INT) }, ","))
end)
