-- Every function of the easing library at fixed inputs: plain Lua, so the values are exact.
local suite = require("harness")

local T_MAX, START, DELTA = 1000, 10, 100
local INPUTS = { 0, 250, 500, 750, 1000 }

suite.run(function()
	local names = {}
	for name, value in pairs(easing) do
		if type(value) == "function" then
			names[#names + 1] = name
		end
	end
	table.sort(names)
	suite.check("easing.count", #names)
	for _, name in ipairs(names) do
		for _, t in ipairs(INPUTS) do
			suite.check("easing." .. name .. "." .. t, easing[name](t, T_MAX, START, DELTA))
		end
	end
end)
