-- coroutine.isyieldable at each point where coroutine.yield succeeds or fails. At every point the case asks
-- isyieldable, then really yields there, and checks both: they must agree. An engine without the function prints nil
-- for every answer, and the case fails.
local suite = require("harness")

local isyieldable = coroutine.isyieldable or function() return nil end

local asked

-- Asks isyieldable, then yields. Where a yield is refused, coroutine.yield raises its error here.
local function here()
	asked = isyieldable()
	coroutine.yield("yielded")
end

-- Runs body in a new coroutine, resumed by resume (coroutine.resume by default), and checks what isyieldable said at
-- here() and whether the yield there reached the resume.
local function probe(name, body, resume)
	asked = nil
	local co = coroutine.create(body)
	local ok, result = (resume or coroutine.resume)(co)
	local yielded = ok == true and result == "yielded" and coroutine.status(co) == "suspended"
	if not yielded then
		suite.info(name .. ": " .. tostring(result))
	end
	suite.check("isyieldable." .. name, asked)
	suite.check("yields." .. name, yielded)
end

local function resumeFromCoroutine(co)
	local _, ok, result = coroutine.resume(coroutine.create(function()
		return coroutine.resume(co)
	end))
	return ok, result
end

local function resumeInPcall(co)
	local ok, result
	pcall(function()
		ok, result = coroutine.resume(co)
	end)
	return ok, result
end

local function resumeTwice(co)
	coroutine.resume(co)
	return coroutine.resume(co)
end

suite.run(function()
	suite.check("isyieldable.type", type(coroutine.isyieldable))

	-- The main thread, in a listener the Simulator calls, outside the harness's coroutine. A bare yield there would
	-- end the case with a Lua error, so it is made under pcall.
	suite.wait(function(resume)
		timer.performWithDelay(1, function()
			suite.check("isyieldable.mainThread", isyieldable())
			local ok, err = pcall(coroutine.yield, "yielded")
			if not ok then
				suite.info("mainThread: " .. tostring(err))
			end
			suite.check("yields.mainThread", ok)
			resume()
		end)
	end)

	probe("coroutine", here)
	probe("nested", here, resumeFromCoroutine)
	probe("startedInPcall", here, resumeInPcall)

	probe("pcall", function()
		local ok, err = pcall(here)
		if not ok then
			error(err, 0)
		end
	end)
	probe("indexMetamethod", function()
		return setmetatable({}, { __index = here }).key
	end)
	probe("forIterator", function()
		for _ in here do
		end
	end)
	probe("gsubCallback", function()
		string.gsub("x", "x", here)
	end)

	probe("afterResume", function()
		coroutine.yield("first")
		here()
	end, resumeTwice)
	probe("afterCaughtError", function()
		pcall(error, "caught")
		here()
	end)
end)
