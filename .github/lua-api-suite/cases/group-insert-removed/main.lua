-- Inserting a removed object into a group, or drawing it in a canvas texture. In the frame that removes it, the object
-- can still go back. From the next frame on its table is a plain one, and the call raises an error that pcall catches.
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

local function newRect()
	return display.newRect(20, 30, 10, 10)
end

-- The file and line before "ERROR:" differ between runs.
local function checkError(name, call, ...)
	local ok, message = pcall(call, ...)
	message = tostring(message)
	suite.check(name .. ".ok", ok)
	suite.check(name .. ".message", message:match("ERROR:.*") or message)
end

suite.run(function()
	local group = display.newGroup()
	local canvas = graphics.newTexture({ type = "canvas", width = 32, height = 32 })

	local reinserted, redrawn = newRect(), newRect()
	reinserted:removeSelf()
	group:insert(reinserted)
	redrawn:removeSelf()
	canvas:draw(redrawn)
	canvas:invalidate()

	local removed = newRect()
	removed:removeSelf()
	local removedGroup = display.newGroup()
	local childOfRemoved = newRect()
	removedGroup:insert(childOfRemoved)
	removedGroup:removeSelf()

	waitFrames()
	suite.check("sameFrame.group.numChildren", group.numChildren)
	suite.check("sameFrame.group.isChild", group[1] == reinserted)
	suite.check("sameFrame.group.x", reinserted.x)
	suite.check("sameFrame.canvas.numChildren", canvas.cache.numChildren)
	suite.check("sameFrame.canvas.x", redrawn.x)

	checkError("removed.insert", group.insert, group, removed)
	checkError("removed.insertAtIndex", group.insert, group, 1, removed)
	checkError("removed.draw", canvas.draw, canvas, removed)
	checkError("childOfRemovedGroup.insert", group.insert, group, childOfRemoved)
	checkError("plainTable.insert", group.insert, group, {})
	checkError("itself.insert", group.insert, group, group)
	checkError("nil.insert", group.insert, group, nil)

	waitFrames()
	group:insert(newRect())
	suite.check("afterErrors.numChildren", group.numChildren)
	canvas:releaseSelf()
end)
