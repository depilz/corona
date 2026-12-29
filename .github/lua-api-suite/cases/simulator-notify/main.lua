-- The Simulator's notify mode: started with -notifyProjectChanges YES, it sends a projectFilesChanged event that lists
-- the changed project files. A listener that returns true keeps the app running; one that returns nothing leaves the
-- change to the relaunch preference, which the args file sets to 1 (always restart). Files are saved the way editors
-- do, by writing a temporary file and renaming it, so the watcher reports the same file more than once. The
-- temporary file and the marker of the second start begin with a dot, which the watcher skips.
local suite = require("harness")

local dir = system.pathForFile("main.lua", system.ResourceDirectory):gsub("main%.lua$", "")
local marker = dir .. ".restarted"

local handled = true
local eventName, seen, order, repeated = nil, {}, {}, 0

Runtime:addEventListener("projectFilesChanged", function(event)
	eventName = event.name
	local inEvent = {}
	for _, file in ipairs(event.files) do
		if inEvent[file] then
			repeated = repeated + 1
		end
		inEvent[file] = true
		if not seen[file] then
			seen[file] = true
			order[#order + 1] = file
		end
	end
	if handled then
		return true
	end
end)

local function sleep(ms)
	suite.wait(function(resume)
		timer.performWithDelay(ms, resume)
	end)
end

local function save(name, text)
	local temp = dir .. ".saving"
	local file = assert(io.open(temp, "w"))
	file:write(text)
	file:close()
	assert(os.rename(temp, dir .. name))
end

-- Waits until every name has been reported, or 5 s, then 1 s more for a second batch of the same saves.
local function waitFor(names)
	local deadline = system.getTimer() + 5000
	suite.wait(function(resume)
		timer.performWithDelay(100, function(event)
			local all = true
			for _, name in ipairs(names) do
				all = all and seen[name]
			end
			if all or system.getTimer() > deadline then
				timer.cancel(event.source)
				resume()
			end
		end, 0)
	end)
	sleep(1000)
end

local function reported()
	local files = {}
	for index, file in ipairs(order) do
		files[index] = file
	end
	table.sort(files)
	return table.concat(files, ",")
end

suite.run(function()
	local file = io.open(marker, "r")
	if file then
		-- Second start: one more change, reported and handled, and the app keeps running.
		file:close()
		suite.check("second.started", true)
		save("sub/b.lua", "return 3\n")
		waitFor({ "sub/b.lua" })
		suite.check("second.files", reported())
		suite.check("second.repeated", repeated)
		return
	end

	-- First start: two files changed at once, handled.
	sleep(500)
	save("a.lua", "return 1\n")
	save("sub/b.lua", "return 2\n")
	waitFor({ "a.lua", "sub/b.lua" })
	suite.check("first.event", eventName)
	suite.check("first.files", reported())
	suite.check("first.count", #order)
	suite.check("first.repeated", repeated)

	-- Not handled: the preference restarts the app, and the second start takes over.
	handled = false
	file = assert(io.open(marker, "w"))
	file:close()
	save("a.lua", "return 2\n")
	sleep(8000)
	suite.check("first.restarted", false)
end)
