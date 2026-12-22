-- The Lua API suite's harness. A case's main.lua does:
--
--     local suite = require("harness")
--     suite.run(function()
--         suite.check("display.contentWidth", display.contentWidth)
--         suite.wait(function(resume) timer.performWithDelay(1, resume) end)
--         suite.checkNear("rect.xMin", rect.contentBounds.xMin, 1e-4)
--     end)
--
-- It prints, one per line (the runner reads them from stdout, a device runner from the device log):
--
--     SUITE START <case>
--     SUITE CHECK <name>=<value>   compared with the case's golden file
--     SUITE INFO <text>            not compared
--     SUITE DONE
--
-- The case body runs in a coroutine; suite.wait(start) calls start(resume) and waits until resume is called. The
-- case ends when the body returns or calls suite.done(): DONE is printed and the app exits 0. Any Lua error, in the
-- body or in a listener, prints INFO with the error and exits 1, with no DONE line.
--
-- suite_env.lua is written by the runner: the case name and the address of its local HTTP server.

local env = require("suite_env")

local suite = {
	case = env.case,
	server = "http://" .. env.host .. ":" .. env.port .. "/",
}

local finished = false

local function escape(text)
	return (text:gsub("[\\\n\r\t]", { ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }))
end

local function formatNumber(value)
	if value ~= value then
		return "nan"
	elseif value == math.huge then
		return "inf"
	elseif value == -math.huge then
		return "-inf"
	elseif value == math.floor(value) and math.abs(value) < 2^53 then
		return string.format("%d", value)
	end
	return string.format("%.17g", value)
end

local function formatValue(value)
	local kind = type(value)
	if kind == "number" then
		return formatNumber(value)
	elseif kind == "string" then
		return escape(value)
	elseif kind == "boolean" or kind == "nil" then
		return tostring(value)
	end
	error("check value must be a number, string, boolean or nil, got " .. kind, 3)
end

local function checkName(name)
	if type(name) ~= "string" or not name:match("^[^%s=]+$") then
		error("check name must be a non-empty string with no space and no '=': " .. tostring(name), 3)
	end
end

local function fail(message)
	if finished then
		return
	end
	finished = true
	print("SUITE INFO error: " .. escape(tostring(message)))
	os.exit(1)
end

function suite.check(name, value)
	checkName(name)
	print("SUITE CHECK " .. name .. "=" .. formatValue(value))
end

-- Prints the value rounded to the epsilon's decimals: eps 1e-4 prints 4 decimals.
function suite.checkNear(name, value, eps)
	checkName(name)
	if type(value) ~= "number" or type(eps) ~= "number" or not (eps > 0) then
		error("checkNear needs a number value and an epsilon above 0", 2)
	end
	local decimals = math.max(0, math.ceil(-math.log(eps) / math.log(10) - 1e-9))
	local text = string.format("%." .. decimals .. "f", value)
	if tonumber(text) == 0 then
		text = string.format("%." .. decimals .. "f", 0)
	end
	print("SUITE CHECK " .. name .. "=" .. text)
end

function suite.info(text)
	print("SUITE INFO " .. escape(tostring(text)))
end

function suite.done()
	if finished then
		return
	end
	finished = true
	print("SUITE DONE")
	os.exit(0)
end

local runner

-- resume may be called before start returns, or more than once (a timer with iterations): only the first call counts.
function suite.wait(start)
	local ready, waiting = false, false
	start(function()
		if ready then
			return
		end
		ready = true
		if waiting then
			local ok, err = coroutine.resume(runner)
			if not ok then
				fail(err)
			end
		end
	end)
	if not ready then
		waiting = true
		coroutine.yield()
	end
end

function suite.run(body)
	print("SUITE START " .. suite.case)
	runner = coroutine.create(function()
		body()
		suite.done()
	end)
	local ok, err = coroutine.resume(runner)
	if not ok then
		fail(err)
	end
end

Runtime:addEventListener("unhandledError", function(event)
	fail(event.errorMessage)
	return true
end)

audio.setVolume(0)

return suite
