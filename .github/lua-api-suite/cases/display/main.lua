-- The content area of a letterbox 320x480 config, only the values that do not depend on the Simulator skin; and the
-- stencil clear values.
local suite = require("harness")

-- Sets a negative clear value and prints the low 8 bits of what comes back: a negative number may be read back as
-- itself or as a large positive one, and both have the same low bits.
local function checkStencilClear(key)
	local old = display.getDefault(key)
	for _, value in ipairs({ -1, -200 }) do
		display.setDefault(key, value)
		suite.check(key .. "(" .. value .. ")%256", display.getDefault(key) % 256)
	end
	display.setDefault(key, old)
end

suite.run(function()
	suite.check("display.contentWidth", display.contentWidth)
	suite.check("display.contentHeight", display.contentHeight)
	suite.check("display.contentCenterX", display.contentCenterX)
	suite.check("display.contentCenterY", display.contentCenterY)
	checkStencilClear("stencilClearValue")
	checkStencilClear("stencilComponentClearValue")
end)
