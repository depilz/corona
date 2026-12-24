-- loadtext compiles Lua source as loadstring does, and refuses precompiled chunks, which start with byte 27.
local suite = require("harness")

suite.run(function()
	local function checkRefused(name, ...)
		local chunk, message = loadtext(...)
		suite.check("refused." .. name, chunk)
		suite.check("refused." .. name .. ".message", message)
	end

	suite.check("text.result", loadtext("return ... + 1")(41))
	suite.check("text.number", (loadtext(12)))
	suite.check("text.withZero", loadtext("return '\0a'")() == "\0a")
	suite.check("empty.results", select("#", loadtext("")()))

	-- Errors carry the chunk name, which is the source itself when none is given.
	local sources = {
		syntax = "x =",
		comment = "--[[",
		spaceThenBinary = " \27Lua",
		markThenBinary = "\239\187\191\27Lua",
	}
	for name, source in pairs(sources) do
		local chunk, message = loadtext(source)
		local _, expected = loadstring(source)
		suite.check(name .. ".chunk", chunk)
		suite.check(name .. ".sameMessage", message == expected)
	end
	suite.check("named.message", select(2, loadtext("x = = 1", "=named")))

	local binary = string.dump(function()
		return "binary"
	end)
	checkRefused("whole", binary)
	checkRefused("named", binary, "=named")
	checkRefused("cut", binary:sub(1, 10))
	checkRefused("firstByte", "\27")
	checkRefused("notReallyBinary", "\27 return 1")
	suite.check("loadstring.binary", loadstring(binary)())

	suite.check("wrongType.source", (pcall(loadtext, {})))
	suite.check("wrongType.none", (pcall(loadtext)))
	suite.check("wrongType.name", (pcall(loadtext, "return 1", {})))

	-- It is a loader, not a sandbox: the chunk sees every global, unless setfenv limits it.
	suite.check("globals.seen", loadtext("return loadstring")() == loadstring)
	suite.check("globals.limited", setfenv(loadtext("return loadstring"), {})())
end)
