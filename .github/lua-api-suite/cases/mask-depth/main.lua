-- Masks nested past the limit of 3: containers, an object's own mask and text. What is past the limit is drawn without
-- its mask and stays clipped by the outer 3. mask.png is 64x64, white only in a strip on its left (x 8 to 24).
local suite = require("harness")

local X, Y = display.contentCenterX, display.contentCenterY
local COLORS = { ["1,0,0"] = "red", ["0,1,0"] = "green", ["0,0,1"] = "blue", ["1,1,1"] = "white" }

display.newRect(X, Y, 1000, 1000):setFillColor(0, 0, 1)

-- colorSample calls its listener before it returns: it needs a timer of its own, and so does resume.
local function sampleColor(x, y)
	local color
	suite.wait(function(resume)
		timer.performWithDelay(1, function()
			display.colorSample(x, y, function(event)
				color = string.format("%g,%g,%g", event.r, event.g, event.b)
				timer.performWithDelay(1, resume)
			end)
		end)
	end)
	return COLORS[color] or color
end

local function checkColor(name, x, y)
	suite.check(name, sampleColor(x, y))
end

-- Returns the containers, the outermost first.
local function nestContainers(depth)
	local containers = {}
	for i = 1, depth do
		local container = display.newContainer(100, 100)
		if i == 1 then
			container:translate(X, Y)
		else
			containers[i - 1]:insert(container)
		end
		containers[i] = container
	end
	return containers
end

local function addRect(parent, y, width, height, r, g)
	local rect = display.newRect(parent, 0, y, width, height)
	rect:setFillColor(r, g, 0)
	return rect
end

suite.run(function()
	for depth = 3, 6 do
		local containers = nestContainers(depth)
		addRect(containers[depth], 0, 300, 60, 1, 0)
		checkColor("depth" .. depth .. ".inside", X, Y)
		checkColor("depth" .. depth .. ".outside", X + 80, Y)
		containers[1]:removeSelf()
	end

	-- A sibling drawn after the refused container.
	local containers = nestContainers(4)
	addRect(containers[4], -20, 300, 20, 1, 0)
	addRect(containers[3], 20, 300, 20, 0, 1)
	checkColor("sibling.refused.inside", X, Y - 20)
	checkColor("sibling.refused.outside", X + 80, Y - 20)
	checkColor("sibling.inside", X, Y + 20)
	checkColor("sibling.outside", X + 80, Y + 20)
	containers[1]:removeSelf()

	-- One mask on two objects: refused on the red one, inside 3 containers, then applied to the green one, inside 1.
	-- The green one covers the red one only in the mask's strip.
	local mask = graphics.newMask("mask.png")
	containers = nestContainers(3)
	addRect(containers[3], 0, 64, 64, 1, 0):setMask(mask)
	checkColor("ownMask.refused.strip", X - 16, Y)
	checkColor("ownMask.refused.rest", X + 16, Y)
	addRect(containers[1], 0, 64, 64, 0, 1):setMask(mask)
	checkColor("ownMask.applied.strip", X - 16, Y)
	checkColor("ownMask.applied.rest", X + 16, Y)
	containers[1]:removeSelf()

	-- Text is a mask too. Where its letters are depends on the font, so this checks only that it is not a white box.
	containers = nestContainers(3)
	display.newText(containers[3], "MMMM", 0, 0, native.systemFont, 40):setFillColor(1, 0, 0)
	suite.check("text.white", sampleColor(X, Y) == "white")
	containers[1]:removeSelf()
end)
