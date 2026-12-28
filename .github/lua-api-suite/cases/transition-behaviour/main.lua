-- What an app sees of transitions and may rely on: update and callback order, transitions made in a callback,
-- cancel, pause and resume inside a callback, how many times each callback fires, targets, delay and onStart,
-- iterations and loop, handle fields, the return from the background and the library's place among the enterFrame
-- listeners. Each part checks only values that are the same on every run.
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

-- blocks ms, then lets the transitions that fell due run in one frame
local function go(ms)
	block(ms)
	frame(2)
end

-- blocks until the clock passes a moment, then lets the transitions that fell due run in one frame
local function past(time)
	while now() < time do end
	frame(2)
end

-- a log of short words; text() joins and empties it
local log = setmetatable({}, {
	__call = function(self, ...)
		local words = {}
		for i = 1, select("#", ...) do words[i] = tostring((select(i, ...))) end
		self[#self + 1] = table.concat(words, ":")
	end,
	__index = {
		text = function(self)
			local text = table.concat(self, " ")
			for i = #self, 1, -1 do self[i] = nil end
			return text == "" and "-" or text
		end,
	},
})

-- a target whose writes are logged as name=value, and the table that holds its values
local function logged(name, start)
	local values = { x = start or 0 }
	return setmetatable({}, {
		__index = values,
		__newindex = function(_, k, v)
			values[k] = v
			log(name .. "=" .. math.floor(v))
		end,
	}), values
end

local part
local function check(name, value)
	suite.check(part .. "." .. name, value)
end

local parts = {}

parts[#parts + 1] = { "order", function()
	local function make(name, time, extra)
		local p = { x = 100, time = time,
			onStart = function() log(name .. ".onStart") end,
			onRepeat = function() log(name .. ".onRepeat") end,
			onComplete = function() log(name .. ".onComplete") end }
		for k, v in pairs(extra or {}) do p[k] = v end
		return transition.to(logged(name), p)
	end
	make("A", 10)
	make("B", 5)
	make("C", 10, { iterations = 2 })
	make("D", 10, { delay = 5 })
	make("E", 10)
	check("1_at_creation", log:text())
	block(20)
	frame()
	check("2_first_frame", log:text())
	frame()
	check("3_all_due_in_one_frame", log:text())
	go(20)
	check("4_next_frame", log:text())
	go(20)
	check("5_last", log:text())
end }

parts[#parts + 1] = { "made_in_a_callback", function()
	local frames = 0
	local function count()
		frames = frames + 1
	end
	Runtime:addEventListener("enterFrame", count)
	local a, b, c = logged("a"), logged("b", 7), logged("c")
	transition.to(a, { x = 1, time = 5, onComplete = function()
		log("a.done")
		transition.to(b, { x = 100, time = 1000, tag = "n", onStart = function() log("b.start") end })
		log("made")
	end })
	transition.to(c, { x = 1, time = 5, onComplete = function() log("c.done") end })
	block(10)
	frame()
	log:text()
	frame()
	check("1_time_1000", log:text())
	transition.cancel("n")
	frame(2)
	log:text()
	-- a chain of time-0 transitions, each made in the onComplete before it
	local n, first, last = 0, nil, nil
	local function chain()
		n = n + 1
		first = first or frames
		last = frames
		if n < 20 then
			transition.to({ x = 0 }, { x = 1, time = 0, onComplete = chain })
		end
	end
	transition.to({ x = 0 }, { x = 1, time = 0, onComplete = chain })
	frame(4)
	check("2_chain_of_20_time_0.frames_used", last - first + 1)
	check("2_chain_of_20_time_0.completed", n)
	-- time 0 made in a frame listener before the library: completes in that frame
	local at = frames
	transition.to({ x = 0 }, { x = 1, time = 0, onComplete = function() log(frames - at) end })
	frame(3)
	check("3_time_0_made_before_the_library_ran.frames_later", log:text())
	-- made in onComplete with a delay that is not over
	transition.to({ x = 0 }, { x = 1, time = 0, onComplete = function()
		at = frames
		transition.to({ x = 0 }, { x = 1, time = 0, delay = 1, onComplete = function() log(frames - at) end })
	end })
	frame(4)
	check("4_time_0_delay_1_made_in_onComplete.frames_later", log:text())
	-- made in onStart after a delay
	transition.to(logged("p"), { x = 1, time = 1000, delay = 1, tag = "n", onStart = function()
		log("p.start")
		transition.to(logged("q", 5), { x = 9, time = 1000, tag = "n" })
	end })
	block(5)
	frame()
	log:text()
	frame()
	check("5_made_in_delayed_onStart", log:text())
	transition.cancel("n")
	Runtime:removeEventListener("enterFrame", count)
end }

-- A, B and C, 10 ms each; B's listener named by key acts once, on A, B or C. With aRepeats, A has 2 iterations.
local function three(key, act, extra, aRepeats)
	local h = {}
	for _, id in ipairs({ "A", "B", "C" }) do
		local t = logged(id)
		h[id .. "target"] = t
		local p = { x = 100, time = 10, tag = id,
			onComplete = function() log(id .. ".done") end, onCancel = function() log(id .. ".cancel") end,
			onPause = function() log(id .. ".pause") end, onResume = function() log(id .. ".resume") end,
			onRepeat = function() log(id .. ".repeat") end }
		if id == "B" then
			for k, v in pairs(extra or {}) do p[k] = v end
		end
		if id == "A" and aRepeats then
			p.iterations = 2
		end
		if id == "B" then
			local old = p[key]
			p[key] = function()
				old()
				if not h.did then
					h.did = true
					act(h)
				end
			end
		end
		h[id] = transition.to(t, p)
	end
	return h
end

parts[#parts + 1] = { "cancel_inside", function()
	local function run(name, act, key, extra)
		three(key, act, extra)
		block(20)
		frame()
		log:text()
		frame()
		local first = log:text()
		go(15)
		go(15)
		check(name, first .. " | " .. log:text())
		transition.cancelAll()
		frame(2)
		log:text()
	end
	run("0_nothing", function() end, "onComplete")
	run("1_cancel_self_in_onComplete", function(h) transition.cancel(h.B) end, "onComplete")
	run("2_cancel_earlier_completed_this_frame", function(h) transition.cancel(h.A) end, "onComplete")
	run("3_cancel_later_handle", function(h) transition.cancel(h.C) end, "onComplete")
	run("4_cancel_later_tag", function() transition.cancel("C") end, "onComplete")
	run("5_cancel_later_target", function(h) transition.cancel(h.Ctarget) end, "onComplete")
	run("6_cancelAll", function() transition.cancelAll() end, "onComplete")
	run("7_cancel_self_in_onRepeat", function(h) transition.cancel(h.B) end, "onRepeat", { iterations = 3 })
	run("8_repeat_3_nothing", function() end, "onRepeat", { iterations = 3 })
	run("9_cancel_nil", function() transition.cancel() end, "onComplete")
end }

parts[#parts + 1] = { "pause_inside", function()
	local function run(name, act, key, extra, after)
		local h = three(key, act, extra, extra ~= nil)
		block(35)
		frame()
		log:text()
		frame()
		local first = log:text()
		go(15)
		go(15)
		local second = log:text()
		if after then
			after(h)
			frame(2)
			go(15)
			second = second .. " | " .. log:text()
		end
		check(name, first .. " | " .. second)
		transition.cancelAll()
		frame(2)
		log:text()
	end
	run("1_pause_later_then_resume", function(h) transition.pause(h.C) end, "onComplete", nil,
		function(h) transition.resume(h.C) end)
	run("2_pause_and_resume_later_at_once", function(h) transition.pause(h.C) transition.resume(h.C) end, "onComplete")
	run("3_pause_self_in_onComplete_then_resume", function(h) transition.pause(h.B) end, "onComplete", nil,
		function(h) transition.resume(h.B) end)
	run("4_pause_self_in_onRepeat_then_resume", function(h) transition.pause(h.B) end, "onRepeat",
		{ iterations = 2 }, function(h) transition.resume(h.B) end)
	run("5_pause_earlier_in_onRepeat_then_resume", function(h) transition.pause(h.A) end, "onRepeat",
		{ iterations = 2 }, function(h) transition.resume(h.A) end)
	run("6_pauseAll_in_onRepeat_then_resumeAll", function() transition.pauseAll() end, "onRepeat",
		{ iterations = 2 }, function() transition.resumeAll() end)
end }

parts[#parts + 1] = { "counts", function()
	local n
	local function new(extra)
		n = { pause = 0, resume = 0, cancel = 0, done = 0 }
		local p = { x = 100, time = 200,
			onPause = function() n.pause = n.pause + 1 end, onResume = function() n.resume = n.resume + 1 end,
			onCancel = function() n.cancel = n.cancel + 1 end, onComplete = function() n.done = n.done + 1 end }
		for k, v in pairs(extra or {}) do p[k] = v end
		return transition.to({ x = 0 }, p)
	end
	local function report(name)
		check(name, "pause " .. n.pause .. " resume " .. n.resume .. " cancel " .. n.cancel .. " done " .. n.done)
	end
	local a = new()
	transition.pause(a) transition.pause(a) report("01_pause_twice")
	transition.resume(a) transition.resume(a) report("02_then_resume_twice")
	transition.pause(a) transition.resume(a) report("03_then_pause_resume")
	transition.cancel(a) transition.cancel(a) report("04_then_cancel_twice")
	frame(2) transition.cancel(a) report("05_then_cancel_after_removed")
	a = new()
	transition.resume(a) report("06_resume_never_paused")
	transition.resume(a) report("07_resume_never_paused_twice")
	sleep(300) report("08_it_still_completes")
	transition.cancel(a) transition.pause(a) transition.resume(a) report("09_cancel_pause_resume_of_a_finished_one")
	a = new()
	transition.pause(a) transition.cancel(a) report("10_cancel_a_paused_one")
	frame(2) check("10_removed_from_the_list", #transition._transitionTable)
	a = new()
	transition.cancel(a) transition.pause(a) transition.resume(a) report("11_pause_resume_after_cancel")
	a = new()
	transition.pause(a) sleep(300) report("12_paused_300ms")
	transition.resume(a) frame(2) report("12_just_resumed")
	sleep(260) report("12_after_resume")
	a = new()
	transition.pause(a) transition.resume(a) sleep(300) report("13_pause_resume_same_tick_then_completes")
	a = new({ delay = 50 })
	transition.pause(a) sleep(300) report("14_paused_in_its_delay")
	transition.resume(a) sleep(320) report("14_after_resume")
	a = new()
	transition.resume(a) frame(2) transition.pause(a) sleep(300) report("15_resume_never_paused_then_pause_holds")
	transition.cancel(a)
	a = new()
	check("16_returns", select("#", transition.cancel(a)) .. " " .. select("#", transition.pause(a)) .. " "
		.. select("#", transition.resume(a)))
	transition.cancelAll()
	frame(2)
	check("17_cancel_number_ok", (pcall(transition.cancel, 5)))
	check("17_cancel_foreign_table_ok", (pcall(transition.cancel, {})))
end }

parts[#parts + 1] = { "targets", function()
	local objects, h = {}, {}
	local function start()
		transition.cancelAll()
		frame(2)
		log:text()
		objects.o1, objects.o2 = display.newRect(0, 0, 10, 10), display.newRect(0, 0, 10, 10)
		for i, spec in ipairs({ { "A", "o1", "t" }, { "B", "o2", "u" }, { "C", "o1", "u" }, { "D", "o2" } }) do
			local id = spec[1]
			h[id] = transition.to(objects[spec[2]], { [i % 2 == 0 and "y" or "x"] = 100, time = 40, tag = spec[3],
				onPause = function() log(id .. ".pause") end, onResume = function() log(id .. ".resume") end,
				onCancel = function() log(id .. ".cancel") end, onComplete = function() log(id .. ".done") end })
		end
	end
	local function each(name, whatOf)
		start()
		transition.pause(whatOf())
		check(name .. ".1_pause", log:text())
		go(60)
		check(name .. ".2_the_rest_completes", log:text())
		transition.resume(whatOf())
		check(name .. ".3_resume", log:text())
		frame(2)
		go(60)
		check(name .. ".4_completes", log:text())
		start()
		transition.cancel(whatOf())
		check(name .. ".5_cancel", log:text())
		go(60)
		check(name .. ".6_the_rest_completes", log:text())
	end
	each("handle", function() return h.B end)
	each("tag_u", function() return "u" end)
	each("object_o1", function() return objects.o1 end)
	each("empty_tag", function() return "" end)
	each("nil", function() return nil end)
	each("unknown_tag", function() return "zz" end)
	start()
	transition.pauseAll() check("all.1_pauseAll", log:text())
	transition.resumeAll() check("all.2_resumeAll", log:text())
	transition.cancelAll() check("all.3_cancelAll", log:text())
	start()
	transition.cancel("u")
	transition.to(objects.o1, { x = 5, time = 20, tag = "u", onComplete = function() log("new.done") end })
	log:text()
	go(60)
	check("cancel_tag_then_new_with_that_tag_same_tick", log:text())
	start()
	h.A.tag = "moved"
	transition.cancel("moved")
	check("tag_changed_on_the_handle_then_cancel", log:text())
	h.B.tag = nil
	transition.ignoreEmptyReference = true
	transition.cancel(nil)
	check("ignoreEmptyReference_cancel_nil", log:text())
	transition.ignoreEmptyReference = false
	for _, o in pairs(objects) do o:removeSelf() end
end }

parts[#parts + 1] = { "delay", function()
	local t, values = logged("x")
	local params = { x = 100, time = 1000, delay = 200, onStart = function(o) log("start", o == t) end }
	local a = transition.to(t, params)
	params.x = 500
	check("1_at_creation", log:text())
	frame(2)
	check("1_during_delay", log:text())
	-- the start value is read when the delay ends
	values.x = 40
	check("1_delay_field_during", a._delay)
	block(200)
	frame()
	log:text()
	frame()
	check("1_first_frame_after_the_delay", log:text())
	check("1_delay_field_after", a._delay)
	check("1_start_and_finish", a._keysStart.x .. " " .. a._keysFinish.x)
	transition.cancel(a)
	frame(2)
	log:text()
	-- the time the frame was late is not taken from the duration: the move starts at the frame's time
	a = transition.to(t, { x = 100, time = 100, delay = 20, onComplete = function() log("done") end })
	block(300)
	frame()
	log:text()
	frame()
	check("2_blocked_past_delay_and_time.done_in_that_frame", log:text():find("done") ~= nil)
	sleep(150)
	check("2_done_later", log:text():find("done") ~= nil)
	-- no delay: onStart runs inside transition.to, before the handle is returned
	local handle = "unset"
	handle = transition.to({ x = 0 }, { x = 1, onStart = function() log("handle " .. tostring(handle)) end })
	check("3_onStart_before_the_handle_is_returned", log:text())
	transition.cancel(handle)
	handle = transition.to({ x = 0 }, { x = 1, delay = 0, onStart = function() log("sync") end })
	check("4_delay_0", log:text())
	transition.cancel(handle)
	handle = transition.to({ x = 0 }, { x = 1, delay = 20, onStart = function() log("start") end,
		onCancel = function() log("cancel") end })
	transition.cancel(handle)
	sleep(80)
	check("5_cancelled_in_its_delay", log:text())
end }

parts[#parts + 1] = { "iterations", function()
	local function run(name, iterations, rounds)
		local values = { x = 0 }
		local t = setmetatable({}, { __index = values, __newindex = function(_, k, v)
			values[k] = v
			if v == 100 or v == 0 then log(v) end
		end })
		local h = transition.to(t, { x = 100, time = 100, iterations = iterations, onStart = function() log("start") end,
			onRepeat = function() log("repeat") end, onComplete = function() log("done") end })
		block(110)
		frame()
		log:text()
		frame()
		log("iterations:" .. h.iterations .. " |")
		for _ = 2, rounds do
			past(h._timeStart + 101)
			log("iterations:" .. h.iterations .. " |")
		end
		check(name, log:text())
		transition.cancel(h)
		frame(2)
		log:text()
	end
	run("1_iterations_1", 1, 1)
	run("2_iterations_3", 3, 3)
	run("3_iterations_minus_1", -1, 4)
	run("4_iterations_0", 0, 4)
	-- a frame blocked for three iterations and a half
	local h = transition.to({ x = 0 }, { x = 100, time = 100, iterations = 5,
		onRepeat = function() log("repeat") end, onComplete = function() log("done") end })
	block(350)
	frame()
	for _ = 1, 4 do
		frame()
		log("|")
	end
	check("5_blocked_350ms_of_5x100", log:text())
	transition.cancel(h)
	frame(2)
	log:text()
	-- loop
	local o = { x = 0 }
	h = transition.loop(o, { x = 100, time = 40, iterations = 2,
		onRepeat = function() log("repeat") end, onComplete = function() log("done", o.x) end })
	past(h._timeStart + 41)
	past(h._timeStart + 41)
	check("6_loop_2_ends_at_the_start_value", log:text())
end }

parts[#parts + 1] = { "handle_fields", function()
	local before = now()
	local h = transition.to({ x = 0 }, { x = 1, time = 300 })
	local after = now()
	check("1_duration", h._duration)
	check("1_timeStart_is_the_creation_time", h._timeStart >= before and h._timeStart <= after)
	check("2_default_duration", transition.to({ x = 0 }, { x = 1 })._duration)
	transition.cancelAll()
end }

-- The app goes to the background and comes back: the start of a running and of a paused transition moves by the time
-- between, and both complete.
parts[#parts + 1] = { "background", function()
	local done = {}
	local function make(id)
		return transition.to({ x = 0 }, { x = 100, time = 300, onComplete = function() done[id] = true end })
	end
	local running, paused = make("running"), make("paused")
	transition.pause(paused)
	frame(2)
	local runningStart, pausedStart = running._timeStart, paused._timeStart
	local suspended = now()
	Runtime:dispatchEvent({ name = "system", type = "applicationSuspend" })
	sleep(200)
	local away = now() - suspended
	Runtime:dispatchEvent({ name = "system", type = "applicationResume" })
	check("1_running.start_moved_by_the_time_away", math.abs(running._timeStart - runningStart - away) < 5)
	check("1_paused.start_moved_by_the_time_away", math.abs(paused._timeStart - pausedStart - away) < 5)
	check("2_running.not_done_yet", done.running == nil)
	sleep(350)
	check("2_running.completed", done.running == true)
	-- its resume adds the time away a second time, so it needs more than its 300 ms
	transition.resume(paused)
	sleep(700)
	check("3_paused.completed_after_resume", done.paused == true)
end }

parts[#parts + 1] = { "listener_position", function()
	local function list()
		local names = {}
		for i, v in ipairs(Runtime._tableListeners and Runtime._tableListeners.enterFrame or {}) do
			names[i] = v == transition and "transition" or v._name or "other"
		end
		return #names == 0 and "-" or table.concat(names, " ")
	end
	local function app(name)
		Runtime:addEventListener("enterFrame", { _name = name, enterFrame = function() end })
	end
	check("0_start", list())
	transition.to({ x = 0 }, { x = 1, time = 10 })
	app("app1")
	check("1_first_transition_then_app1", list())
	go(20)
	check("2_after_the_list_emptied", list())
	transition.to({ x = 0 }, { x = 1, time = 10, onComplete = function()
		transition.to({ x = 0 }, { x = 1, time = 1000 })
	end })
	app("app2")
	check("3_new_transition", list())
	go(20)
	check("4_the_only_one_ends_and_makes_another", list())
	transition.pauseAll()
	frame(2)
	check("5_all_paused", list())
	transition.cancelAll()
	check("6_cancelled_same_tick", list())
	frame(2)
	check("6_cancelled_next_frame", list())
end }

suite.run(function()
	frame()
	for _, p in ipairs(parts) do
		part = p[1]
		log:text()
		p[2]()
		transition.cancelAll()
		frame(2)
	end
end)
