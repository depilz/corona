-- Lists cut from 1024 entries to 8 give their memory back. Lua's own count is small either way, so the case reads the
-- process's resident memory with ps, and runs only on the Mac.
local suite = require("harness")

local function residentMB()
	local pipe = io.popen("ps -o rss= -p $PPID")
	local kilobytes = tonumber(pipe:read("*l"))
	pipe:close()
	return kilobytes / 1024
end

local function collectTwice()
	collectgarbage("collect")
	collectgarbage("collect")
end

suite.run(function()
	collectTwice()
	local residentBefore, countBefore = residentMB(), collectgarbage("count")

	local lists = {}
	for i = 1, 4000 do
		local list = {}
		for k = 1, 1024 do
			list[k] = k
		end
		for k = 1024, 9, -1 do
			list[k] = nil
		end
		-- Lua resizes a table only when a new key does not fit.
		list.name = "cut"
		lists[i] = list
	end

	collectTwice()
	local residentGrowth = residentMB() - residentBefore
	local countGrowth = (collectgarbage("count") - countBefore) / 1024
	suite.info(("resident +%.1f MB, count +%.2f MB"):format(residentGrowth, countGrowth))
	suite.check("lists.kept", #lists)
	suite.check("lists.countUnder4MB", countGrowth < 4)
	suite.check("lists.residentUnder24MB", residentGrowth < 24)
end)
