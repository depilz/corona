-- network.request GET to the runner's local server, and to a local port nothing listens on. The failed request's
-- response text is the operating system's localized message: printed as INFO, not compared.
local suite = require("harness")

local CLOSED_PORT_URL = "http://127.0.0.1:9/"

local function get(url)
	local result
	suite.wait(function(resume)
		network.request(url, "GET", function(event)
			result = event
			resume()
		end)
	end)
	return result
end

suite.run(function()
	local fixture = get(suite.server .. "fixture.txt")
	suite.check("get.isError", fixture.isError)
	suite.check("get.status", fixture.status)
	suite.check("get.response", fixture.response)
	suite.check("get.bytesTransferred", fixture.bytesTransferred)
	suite.check("get.phase", fixture.phase)

	local closed = get(CLOSED_PORT_URL)
	suite.check("closed.isError", closed.isError)
	suite.check("closed.status", closed.status)
	suite.check("closed.bytesTransferred", closed.bytesTransferred)
	suite.check("closed.phase", closed.phase)
	suite.info("closed.response: " .. tostring(closed.response))
end)
