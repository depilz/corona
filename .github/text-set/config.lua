-- Pixels per content unit, and the two keys under test. text-set.py sets them in the copy it runs.
local scale, physical, color = 1, nil, nil

application = {
	content = {
		width = math.floor( display.pixelWidth / scale ),
		height = math.floor( display.pixelHeight / scale ),
		scale = "letterbox",
		fps = 60,
		physicalTextAlign = physical,
		colorEmoji = color,
	},
}
