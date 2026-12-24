-- A chunk with more lines than Lua can count must give a syntax error. Without the fix the error message is built
-- from a token that was never read, which crashes or gives a meaningless text (lua.org's bug 5.2.3, "Chunk with too
-- many lines may crash Lua"). The reader gives the same million newlines again and again, so this takes seconds but
-- little memory.
local suite = require("harness")

local MAX_PIECES = 2100

suite.run(function()
	local newlines = ("\n"):rep(2^20)
	local pieces = 0
	local chunk, message = load(function()
		pieces = pieces + 1
		return pieces <= MAX_PIECES and newlines or nil
	end)
	suite.check("chunk", chunk)
	suite.check("message.isClean", message:match("^%(load%):%d+: chunk has too many lines$") ~= nil)
	suite.check("stoppedEarly", pieces < MAX_PIECES)
end)
