-- load calls its reader function until it returns nil or an empty string, and never again after that (lua.org's bug
-- 5.1.5-2). Most readers here have text left to give after their end, which must not be read.
local suite = require("harness")

-- Returns how many times load called the reader, and what the loaded chunk returns.
local function loadPieces(...)
	local pieces, calls = { ... }, 0
	local chunk = assert(load(function()
		calls = calls + 1
		return pieces[calls]
	end))
	return calls, chunk()
end

suite.run(function()
	local function check(name, calls, result)
		suite.check(name .. ".calls", calls)
		suite.check(name .. ".result", result)
	end
	check("nothing", loadPieces())
	check("nilFirst", loadPieces(nil, "return 'late'"))
	check("emptyFirst", loadPieces("", "return 'late'"))
	check("nilAfterText", loadPieces("return ", "'early'", nil, " .. 'late'"))
	check("emptyAfterText", loadPieces("return 'early'", "", " .. 'late'"))
end)
