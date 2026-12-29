-- Inserting a copy of a display object's table into a group, after the object was removed. The copy still holds the
-- object's proxy, which has no object any more: the call raises an error that pcall catches.
local suite = require("harness")

local function waitFrames()
	suite.wait(function(resume)
		local frames = 0
		local function onFrame()
			frames = frames + 1
			if frames == 5 then
				Runtime:removeEventListener("enterFrame", onFrame)
				resume()
			end
		end
		Runtime:addEventListener("enterFrame", onFrame)
	end)
end

suite.run(function()
	local group, object = display.newGroup(), display.newRect(20, 30, 10, 10)
	local copy = {}
	for key, value in pairs(object) do
		copy[key] = value
	end
	object:removeSelf()

	waitFrames()
	local ok, message = pcall(group.insert, group, copy)
	message = tostring(message)
	suite.check("copy.insert.ok", ok)
	-- The file and line before "ERROR:" differ between runs.
	suite.check("copy.insert.message", message:match("ERROR:.*") or message)
	suite.check("group.numChildren", group.numChildren)
end)
