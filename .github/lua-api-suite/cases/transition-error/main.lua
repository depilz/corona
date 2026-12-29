-- A listener of transition T1 raises an error in the library's frame: in onComplete, in onRepeat, and in onStart after
-- a delay. Only T1 ends, without onCancel. The transitions before and after it, a paused one, and those made before and
-- after the library's next frame still run and complete, and a tag cancel still reaches a running one.
local suite = require("harness")

-- Waits for the next frame. The case goes on inside a function enterFrame listener, which the Runtime calls before every
-- table listener such as the transition library: so after the previous frame's transitions and before this frame's.
local function frame(n)
	for _ = 1, n or 1 do
		suite.wait(function(resume)
			local function f()
				Runtime:removeEventListener("enterFrame", f)
				resume()
			end
			Runtime:addEventListener("enterFrame", f)
		end)
	end
end

local now = system.getTimer

local function sleep(ms)
	local stop = now() + ms
	repeat frame() until now() >= stop
end

-- blocks the frame for ms
local function block(ms)
	local stop = now() + ms
	while now() < stop do end
end

local function run(name, key, params)
	local done, calls, objects, handles = {}, {}, {}, {}
	local function start(id, time, extra)
		local o = { x = 0 }
		objects[id] = o
		local p = { x = 100, time = time,
			onComplete = function() done[id] = true end,
			onCancel = function() calls[id .. ".onCancel"] = (calls[id .. ".onCancel"] or 0) + 1 end }
		for k, v in pairs(extra or {}) do p[k] = v end
		handles[id] = transition.to(o, p)
	end
	start("T0", 300)
	params[key] = function()
		calls.T1 = (calls.T1 or 0) + 1
		error("planned")
	end
	start("T1", 20, params)
	start("T2", 300)
	start("T3", 5000, { tag = "t" })
	start("P", 300)
	transition.pause(handles.P)
	block(30)
	-- the error would end the case through the harness: the case runs the library's frame itself and catches it
	local ok, err = pcall(Runtime.dispatchEvent, Runtime, { name = "enterFrame", time = now() })
	suite.check(name .. ".frame.ok", ok)
	suite.check(name .. ".frame.error", tostring(err):match("planned") or "none")
	-- made before the library's next frame, and after it
	start("N1", 50)
	frame(2)
	local x2 = objects.T2.x
	start("N2", 50)
	sleep(400)
	transition.resume(handles.P)
	sleep(400)
	for _, id in ipairs({ "T0", "T2", "P", "N1", "N2" }) do
		suite.check(name .. "." .. id .. ".completed", done[id] == true)
	end
	suite.check(name .. ".T2.moved_after_the_error", objects.T2.x ~= x2)
	suite.check(name .. ".T1.listener_calls", calls.T1)
	suite.check(name .. ".T1.completed", done.T1 == true)
	suite.check(name .. ".T3.running", objects.T3.x > 0 and objects.T3.x < 100)
	transition.cancel("t")
	suite.check(name .. ".T3.onCancel_by_tag", calls["T3.onCancel"])
	frame(2)
	suite.check(name .. ".T1.onCancel", calls["T1.onCancel"])
	suite.check(name .. ".left_in_the_list", #transition._transitionTable)
end

suite.run(function()
	frame()
	run("1_onComplete", "onComplete", {})
	run("2_onRepeat", "onRepeat", { iterations = 3 })
	run("3_onStart_after_a_delay", "onStart", { delay = 5 })
end)
