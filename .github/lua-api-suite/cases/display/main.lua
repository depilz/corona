-- The content area of a letterbox 320x480 config. Only the values that do not depend on the Simulator skin.
local suite = require("harness")

suite.run(function()
	suite.check("display.contentWidth", display.contentWidth)
	suite.check("display.contentHeight", display.contentHeight)
	suite.check("display.contentCenterX", display.contentCenterX)
	suite.check("display.contentCenterY", display.contentCenterY)
end)
