-- Pixels per content unit, and the alignment key under test. text-set.py sets both in the copy it runs.
local scale, physical = 1, nil

application = {
	content = {
		width = math.floor( display.pixelWidth / scale ),
		height = math.floor( display.pixelHeight / scale ),
		scale = "letterbox",
		fps = 60,
		physicalTextAlign = physical,
	},
}
