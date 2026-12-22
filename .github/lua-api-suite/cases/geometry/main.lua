-- Bounds of rects and groups after anchor, scale and rotation, and the local/content coordinate round trips.
-- Rotations by multiples of 90 degrees are exact; 30 degrees is compared to 4 decimals.
local suite = require("harness")

local function checkBounds(name, object, eps)
	local bounds = object.contentBounds
	for _, key in ipairs({ "xMin", "yMin", "xMax", "yMax" }) do
		if eps then
			suite.checkNear(name .. "." .. key, bounds[key], eps)
		else
			suite.check(name .. "." .. key, bounds[key])
		end
	end
end

local function checkPoint(name, x, y, eps)
	if eps then
		suite.checkNear(name .. ".x", x, eps)
		suite.checkNear(name .. ".y", y, eps)
	else
		suite.check(name .. ".x", x)
		suite.check(name .. ".y", y)
	end
end

suite.run(function()
	local rect = display.newRect(100, 50, 40, 30)
	checkBounds("rect", rect)
	rect.anchorX, rect.anchorY = 0, 1
	checkBounds("rect.anchor", rect)
	rect.xScale, rect.yScale = 2, 0.5
	checkBounds("rect.scale", rect)
	rect.rotation = 90
	checkBounds("rect.rotate90", rect)
	rect.rotation = 30
	checkBounds("rect.rotate30", rect, 1e-4)

	local group = display.newGroup()
	group.x, group.y = 100, 50
	group.xScale = 2
	local child = display.newRect(group, 10, 20, 40, 30)
	child.anchorX = 0
	checkBounds("group", group)
	checkBounds("group.child", child)
	checkPoint("group.localToContent", group:localToContent(10, 20))
	checkPoint("group.contentToLocal", group:contentToLocal(120, 70))

	group.rotation = 90
	checkBounds("group.rotate90", group)
	checkBounds("group.rotate90.child", child)
	local x, y = group:localToContent(10, 20)
	checkPoint("group.rotate90.localToContent", x, y)
	local localX, localY = group:contentToLocal(x, y)
	checkPoint("group.rotate90.roundTrip", localX, localY, 1e-4)

	group.rotation = 30
	checkBounds("group.rotate30", group, 1e-4)
	checkBounds("group.rotate30.child", child, 1e-4)
	x, y = group:localToContent(10, 20)
	checkPoint("group.rotate30.localToContent", x, y, 1e-4)
	localX, localY = group:contentToLocal(x, y)
	checkPoint("group.rotate30.roundTrip", localX, localY, 1e-4)
end)
