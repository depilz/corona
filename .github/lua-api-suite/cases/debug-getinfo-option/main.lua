-- debug.getinfo with options that start with ">", which only the C API may use: it must refuse them. Without the
-- check, the call takes whatever is on top of the stack for a function (lua.org's bug 5.4.2, "Parameter 'what' of
-- 'debug.getinfo' cannot start with '>'").
local suite = require("harness")

local function isRefused(...)
	local ok, message = pcall(debug.getinfo, ...)
	return not ok and message:find("invalid option", 1, true) ~= nil
end

suite.run(function()
	local thread = coroutine.create(function()
		coroutine.yield()
	end)
	coroutine.resume(thread)

	suite.check("refused.level", isRefused(1, ">S"))
	suite.check("refused.alone", isRefused(1, ">"))
	suite.check("refused.function", isRefused(print, ">S"))
	suite.check("refused.thread", isRefused(thread, 1, ">S"))
	suite.check("refused.unknown", isRefused(1, "X"))

	suite.check("level.what", debug.getinfo(1, "S").what)
	suite.check("function.what", debug.getinfo(print, "S").what)
	suite.check("thread.what", debug.getinfo(thread, 1, "S").what)
	suite.check("default.func", debug.getinfo(isRefused).func == isRefused)
	suite.check("noSuchLevel", debug.getinfo(1000, "S"))
end)
