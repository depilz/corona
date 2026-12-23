-- graphics.newImageSheet frames, from a grid and from a frames table, and display.newSprite sequences, on the
-- 64x32 sheet.png beside this file.
local suite = require("harness")

local function checkFrames(name, sheet, frames)
	for _, frame in ipairs(frames) do
		local image = display.newImage(sheet, frame)
		suite.check(name .. ".frame" .. frame .. ".width", image.width)
		suite.check(name .. ".frame" .. frame .. ".height", image.height)
	end
end

local function checkSprite(name, sprite)
	suite.check(name .. ".sequence", sprite.sequence)
	suite.check(name .. ".numFrames", sprite.numFrames)
	suite.check(name .. ".frame", sprite.frame)
	suite.check(name .. ".width", sprite.width)
	suite.check(name .. ".height", sprite.height)
end

suite.run(function()
	local grid = graphics.newImageSheet("sheet.png", { width = 16, height = 16, numFrames = 8 })
	suite.check("grid.loaded", grid ~= nil)
	checkFrames("grid", grid, { 1, 4, 8 })

	local rects = graphics.newImageSheet("sheet.png", {
		frames = {
			{ x = 0, y = 0, width = 16, height = 16 },
			{ x = 16, y = 0, width = 32, height = 16 },
			{ x = 0, y = 16, width = 64, height = 16 },
		},
	})
	suite.check("rects.loaded", rects ~= nil)
	checkFrames("rects", rects, { 1, 2, 3 })

	local sprite = display.newSprite(grid, {
		{ name = "all", start = 1, count = 8, time = 800 },
		{ name = "picked", frames = { 2, 4, 6 } },
	})
	checkSprite("sprite", sprite)
	suite.check("sprite.isPlaying", sprite.isPlaying)
	sprite:setFrame(5)
	checkSprite("sprite.setFrame5", sprite)
	sprite:setSequence("picked")
	checkSprite("sprite.picked", sprite)
	sprite:setFrame(3)
	checkSprite("sprite.picked.setFrame3", sprite)

	local mixed = display.newSprite(rects, { name = "mixed", start = 1, count = 3 })
	checkSprite("mixed", mixed)
	mixed:setFrame(3)
	checkSprite("mixed.setFrame3", mixed)
end)
