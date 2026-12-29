-- A projectFilesChanged listener that raises an error has not handled the change: the relaunch preference, which the
-- args file sets to 1 (always restart), restarts the app. The case prints its own SUITE lines, because the harness
-- ends a case on any Lua error, and its unhandledError listener keeps the error alert from blocking the run. The
-- marker of the second start begins with a dot, which the watcher skips.
print("SUITE START simulator-notify-error")

Runtime:addEventListener("unhandledError", function()
	return true
end)

local dir = system.pathForFile("main.lua", system.ResourceDirectory):gsub("main%.lua$", "")
local marker = dir .. ".restarted"

local function finish()
	print("SUITE DONE")
	os.exit(0)
end

local file = io.open(marker, "r")
if file then
	file:close()
	print("SUITE CHECK restarted=true")
	finish()
end

Runtime:addEventListener("projectFilesChanged", function(event)
	print("SUITE CHECK listener=" .. table.concat(event.files, ","))
	error("listener failed")
end)

timer.performWithDelay(500, function()
	file = assert(io.open(marker, "w"))
	file:close()
	file = assert(io.open(dir .. "changed.lua", "w"))
	file:write("return 1\n")
	file:close()
	timer.performWithDelay(8000, function()
		print("SUITE CHECK restarted=false")
		finish()
	end)
end)
