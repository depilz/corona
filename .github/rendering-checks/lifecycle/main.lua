-- Fills the screen with one colour and turns a square every frame. Keeps "frame=<n> suspend=<n> resume=<n>" in
-- Documents/lua-state, which the present counter copies into its log, so a check can tell whether Lua frames advance.
-- It writes the file once at start too, so a second launch never shows the first process's counts.
local STATE = system.pathForFile("lua-state", system.DocumentsDirectory)
local WRITE_EVERY = 10

display.newRect(display.contentCenterX, display.contentCenterY, display.actualContentWidth, display.actualContentHeight)
	:setFillColor(0.9, 0.4, 0.1)
local square = display.newRect(display.contentCenterX, display.contentCenterY, 100, 100)
local frame, suspends, resumes = 0, 0, 0

local function save()
	local f = io.open(STATE, "w")
	if f then
		f:write(string.format("frame=%d suspend=%d resume=%d", frame, suspends, resumes))
		f:close()
	end
end
save()

Runtime:addEventListener("enterFrame", function()
	frame = frame + 1
	square.rotation = frame
	if frame % WRITE_EVERY == 1 then
		save()
	end
end)

Runtime:addEventListener("system", function(event)
	if event.type == "applicationSuspend" then
		suspends = suspends + 1
	elseif event.type == "applicationResume" then
		resumes = resumes + 1
	end
	save()
end)
