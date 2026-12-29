-- What an app sees of timers and may rely on: fire order, ties, delay 0 and negative delays, catching up, calls
-- inside a callback, return values, the event, tags, handle fields and the library's place among the enterFrame
-- listeners. Each part checks only values that are the same on every run.
local suite = require("harness")

-- Waits for the next frame. The case goes on inside a function enterFrame listener, which the Runtime calls before every
-- table listener such as the timer library: so after the previous frame's timers and before this frame's.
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

-- blocks ms, then lets the timers that fell due run in one frame
local function go(ms)
	block(ms)
	frame(2)
end

-- blocks until the clock passes a moment, then lets the timers that fell due run in one frame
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

local function clearPaused()
	for i = #timer._pausedTimers, 1, -1 do timer._pausedTimers[i] = nil end
end

local part
local function check(name, value)
	suite.check(part .. "." .. name, value)
end

local parts = {}

parts[#parts + 1] = { "order", function()
	for _, d in ipairs({ 5, 1, 4, 2, 3 }) do timer.performWithDelay(d, function() log(d) end) end
	go(10)
	check("delays_5_1_4_2_3", log:text())
	-- made at different moments, due in one frame
	timer.performWithDelay(20, function() log("early20") end)
	block(5)
	timer.performWithDelay(10, function() log("late10") end)
	go(30)
	check("made_later_but_due_sooner", log:text())
end }

parts[#parts + 1] = { "ties", function()
	local function tie(n, delay, iterations, names)
		for try = 1, math.huge do
			-- cancelled tries wait in the run list and slow the next ones down: let them leave now and then
			if try % 10 == 0 then sleep(delay + 50) log:text() end
			local list, same = {}, true
			for i = 1, n do list[i] = timer.performWithDelay(delay, function() log(names[i]) end, iterations) end
			for i = 2, n do same = same and list[i]._time == list[1]._time end
			if same then return list end
			if try == 200 then
				-- on a slow device two timers never get the same time: set the tie by hand, the newest last in the run list
				local runlist = timer._runlist
				local first = table.indexOf(runlist, list[n])
				for i = 1, n do
					runlist[first + i - 1] = list[i]
					list[i]._time = list[1]._time
				end
				suite.info("tie set by hand")
				return list
			end
			for i = 1, n do timer.cancel(list[i]) end
		end
	end
	tie(2, 10, 1, { "A", "B" })
	go(20)
	check("clock_tie_2", log:text())
	-- a huge negative delay swallows the clock's digits, so every fire time is the same number
	for i = 1, 6 do timer.performWithDelay(-1e20, function() log(i) end) end
	go(1)
	check("forced_tie_6", log:text())
	-- a tie group among other times
	timer.performWithDelay(5, function() log("x5") end)
	for i = 1, 3 do timer.performWithDelay(-1e20, function() log(i) end) end
	timer.performWithDelay(2, function() log("x2") end)
	go(10)
	check("tie_group_first_then_others", log:text())
	-- two repeating timers that tie swap their order on every round
	for _, within in ipairs({ false, true }) do
		timer.allowIterationsWithinFrame = within
		local list = tie(2, 100, 0, { "A", "B" })
		log:text()
		for _ = 1, 5 do past(list[1]._time + 1) log("|") end
		check("repeating_tie_rounds." .. tostring(within), log:text())
		check("repeating_tie_still_equal." .. tostring(within), list[1]._time == list[2]._time)
		timer.cancel(list[1])
		timer.cancel(list[2])
	end
	-- 1 ms apart, the order survives pause( tag ) and resume( tag )
	for i, name in ipairs({ "A", "B", "C" }) do timer.performWithDelay(20 + i, function() log(name) end, 1, "t") end
	timer.pause("t")
	frame(2)
	timer.resume("t")
	go(40)
	check("pause_tag_resume_tag_1ms_apart", log:text())
end }

parts[#parts + 1] = { "delay0", function()
	local frameCount = 0
	local function tick() frameCount = frameCount + 1 end
	Runtime:addEventListener("enterFrame", tick)
	local at
	local function trial(name, delay, blockMs)
		timer.performWithDelay(1, function()
			at = frameCount
			local h = timer.performWithDelay(delay, function() log(frameCount - at) end)
			check(name .. ".due_minus_frame_time_positive", h._time > Runtime.getFrameStartTime())
			if blockMs then block(blockMs) end
		end)
		go(3)
		frame(4)
		check(name .. ".frames_later", log:text())
	end
	trial("delay_0", 0)
	trial("delay_0_then_block_50ms", 0, 50)
	trial("delay_minus_100", -100)
	-- from a function enterFrame listener, that is before the timers of the frame
	at = frameCount
	timer.performWithDelay(0, function() log(frameCount - at) end)
	frame(4)
	check("delay_0_from_function_enterFrame_listener.frames_later", log:text())
	at = frameCount
	timer.performWithDelay(-5, function() log(frameCount - at) end)
	frame(4)
	check("delay_minus_5_from_function_enterFrame_listener.frames_later", log:text())
	-- a delay-0 repeating timer: once per frame
	local n = 0
	local R = timer.performWithDelay(0, function() n = n + 1 end, 0)
	frame(11)
	check("delay_0_repeating.fires_in_11_frames", n)
	timer.cancel(R)
	-- negative delays made in a callback, among due timers: they jump the queue
	timer.performWithDelay(1, function() log("A") timer.performWithDelay(-100, function() log("new") end) end)
	timer.performWithDelay(2, function() log("B") end)
	go(5)
	check("negative_delay_inside_callback_jumps_before_B", log:text())
	Runtime:removeEventListener("enterFrame", tick)
	-- a chain of 50 negative delays runs in one frame
	local chain = 0
	local function again()
		chain = chain + 1
		if chain < 50 then timer.performWithDelay(-1000, again) end
	end
	timer.performWithDelay(1, again)
	go(3)
	check("negative_delay_chain_of_50_in_one_frame", chain)
end }

parts[#parts + 1] = { "catchup", function()
	local function trial(name, within)
		timer.allowIterationsWithinFrame = within
		local n, counts, late = 0, {}, {}
		local R = timer.performWithDelay(100, function(e) n = n + 1 counts[#counts + 1] = e.count late[#late + 1] = e.time end, 0)
		timer.allowIterationsWithinFrame = false -- read when the timer is made, not when it fires
		block(540)
		frame()
		for _ = 1, 5 do
			local before = n
			frame()
			log(n - before)
		end
		if within then log[3], log[4], log[5] = nil, nil, nil end -- its 6th fire comes in one of these frames
		check(name .. ".fires_per_frame_in_the_next_frames", log:text())
		check(name .. ".counts", table.concat(counts, " ", 1, 5))
		check(name .. ".same_event_time_for_the_first_two", late[1] == late[2])
		local base = R._time
		sleep(400)
		check(name .. ".grid_kept", math.abs((R._time - base) / 100 - math.floor((R._time - base) / 100 + 0.5)) < 1e-6)
		timer.cancel(R)
		sleep(150)
	end
	trial("false", false)
	trial("true", true)
	-- two repeating timers, both late
	for _, within in ipairs({ false, true }) do
		timer.allowIterationsWithinFrame = within
		local A = timer.performWithDelay(100, function() log("A") end, 0)
		local B = timer.performWithDelay(160, function() log("B") end, 0)
		block(420)
		frame()
		for _ = 1, within and 1 or 2 do frame() log("|") end
		check("two_late_A100_B160." .. tostring(within), log:text())
		timer.cancel(A)
		timer.cancel(B)
		sleep(200)
	end
	-- finite iterations, all owed
	timer.allowIterationsWithinFrame = true
	timer.performWithDelay(10, function(e) log(e.count) end, 4)
	go(100)
	check("four_iterations_true", log:text())
	timer.allowIterationsWithinFrame = false
	timer.performWithDelay(10, function(e) log(e.count) end, 4)
	go(100)
	check("four_iterations_false_first_frame", log:text())
	frame(4)
	check("four_iterations_false_next_4_frames", log:text())
end }

parts[#parts + 1] = { "in_callback", function()
	local function three(act, iterations)
		local h = {}
		for i, name in ipairs({ "A", "B", "C" }) do
			h[name] = timer.performWithDelay(iterations and 100 + i or i, function()
				log(name)
				if name == "B" and not h.done then h.done = true act(h) end
			end, iterations or 1)
		end
		return h
	end
	local function trial(name, act, iterations)
		local h = three(act, iterations)
		go(iterations and 105 or 5)
		local first = log:text()
		sleep(iterations and 130 or 50)
		check(name .. ".frame_then_later", first .. " | " .. log:text())
		for _, n in ipairs({ "A", "B", "C" }) do timer.cancel(h[n]) end
		clearPaused()
		sleep(150)
	end
	trial("one_shot.B_cancels_itself", function(h) timer.cancel(h.B) end)
	trial("one_shot.B_cancels_A_already_fired", function(h) timer.cancel(h.A) end)
	trial("one_shot.B_cancels_C_due", function(h) timer.cancel(h.C) end)
	trial("one_shot.B_cancelAll", function() timer.cancelAll() end)
	trial("one_shot.B_pauses_C_due", function(h) timer.pause(h.C) end)
	trial("one_shot.B_pauses_and_resumes_C_due", function(h) timer.pause(h.C) timer.resume(h.C) end)
	trial("one_shot.B_pauses_and_resumes_itself", function(h) timer.pause(h.B) timer.resume(h.B) end)
	trial("repeating.nothing", function() end, 0)
	trial("repeating.B_cancels_itself", function(h) timer.cancel(h.B) end, 0)
	trial("repeating.B_cancels_A_already_fired", function(h) timer.cancel(h.A) end, 0)
	trial("repeating.B_cancels_C_due", function(h) timer.cancel(h.C) end, 0)
	trial("repeating.B_pauses_itself", function(h) timer.pause(h.B) end, 0)
	trial("repeating.B_pauses_A_already_fired", function(h) timer.pause(h.A) end, 0)
	trial("repeating.B_pauses_C_due", function(h) timer.pause(h.C) end, 0)
	trial("repeating.B_pauses_and_resumes_C_due", function(h) timer.pause(h.C) timer.resume(h.C) end, 0)
	-- C, due in this frame and paused by B, is resumed 100 ms later: it is due at once
	local h = three(function(h) check("paused_due_timer.pause_returns_0_or_less", timer.pause(h.C) <= 0) end)
	go(5)
	sleep(100)
	log:text()
	check("paused_due_timer.resume_returns_0_or_less", timer.resume(h.C) <= 0)
	frame()
	check("paused_due_timer.after_the_frame_of_the_resume", log:text())
	frame()
	check("paused_due_timer.after_the_next_frame", log:text())
	-- an overdue paused timer resumed inside a callback fires in the same frame, after those due before it
	local P = timer.performWithDelay(1, function() log("P") end)
	block(3)
	timer.pause(P)
	timer.performWithDelay(1, function() log("L") timer.resume(P) end)
	timer.performWithDelay(2, function() log("M") end)
	go(5)
	check("overdue_P_resumed_in_L.first_frame", log:text())
	frame()
	check("overdue_P_resumed_in_L.next_frame", log:text())
end }

parts[#parts + 1] = { "returns", function()
	local function values(...)
		local out = {}
		for i = 1, select("#", ...) do
			local v = select(i, ...)
			-- a time is rounded to 25 ms, because a slow machine takes a while between two calls; the small numbers are counts
			if type(v) == "number" then v = v < 25 and math.floor(v + 0.5) or math.floor(v / 25 + 0.5) * 25 end
			out[i] = tostring(v)
		end
		return select("#", ...) .. " value(s): " .. table.concat(out, " ")
	end
	local function new(delay, iterations) return timer.performWithDelay(delay, function() end, iterations, "t") end
	local h = new(1000)
	check("cancel_running_1000ms", values(timer.cancel(h)))
	check("cancel_twice", values(timer.cancel(h)))
	check("pause_cancelled", values(timer.pause(h)))
	check("resume_cancelled", values(timer.resume(h)))
	h = new(1000, 5)
	check("cancel_running_5_iterations", values(timer.cancel(h)))
	h = new(1000, 0)
	check("cancel_running_forever", values(timer.cancel(h)))
	h = new(1000, 1)
	check("cancel_running_1_iteration", values(timer.cancel(h)))
	h = new(1000)
	check("pause_running", values(timer.pause(h)))
	check("pause_twice", values(timer.pause(h)))
	check("resume_paused", values(timer.resume(h)))
	check("resume_twice", values(timer.resume(h)))
	timer.pause(h)
	block(50)
	check("cancel_paused_50ms_later", values(timer.cancel(h)))
	h = new(1000)
	timer.pause(h)
	check("cancel_paused", values(timer.cancel(h)))
	check("resume_paused_then_cancelled", values(timer.resume(h)))
	h = new(5)
	go(10)
	local a, b = timer.cancel(h)
	check("cancel_finished.time_negative_and_iterations", tostring(a < 0) .. " " .. tostring(b))
	check("pause_finished", values(timer.pause(h)))
	check("resume_finished", values(timer.resume(h)))
	h = new(100, 3)
	go(110)
	local _, left = timer.cancel(h)
	check("cancel_after_1_of_3_fires.iterations", left)
	h = new(100, 3)
	go(110)
	go(100)
	go(100)
	_, left = timer.cancel(h)
	check("cancel_after_3_of_3_fires.iterations", left)
	new(1000)
	check("tag.cancel", values(timer.cancel("t")))
	new(1000)
	check("tag.pause", values(timer.pause("t")))
	check("tag.resume", values(timer.resume("t")))
	check("all.pauseAll", values(timer.pauseAll()))
	check("all.resumeAll", values(timer.resumeAll()))
	check("all.cancelAll", values(timer.cancelAll()))
	check("tag.unknown_cancel_pause_resume", values(timer.cancel("zz")) .. " " .. values(timer.pause("zz")) .. " " .. values(timer.resume("zz")))
	for _, f in ipairs({ "cancel", "pause", "resume" }) do
		local ok, message = pcall(timer[f], nil)
		check("nil." .. f, tostring(ok) .. " " .. message)
		ok, message = pcall(timer[f], 5)
		check("number." .. f, tostring(ok) .. " " .. message)
		ok = pcall(timer[f], {})
		check("foreign_table." .. f .. ".ok", ok)
	end
	check("performWithDelay_no_listener", values(timer.performWithDelay(10)))
	check("performWithDelay_table_without_timer", values(timer.performWithDelay(10, {})))
	check("performWithDelay_returns", type(timer.performWithDelay(10, function() end)))
	-- the foreign table that pause() put in the paused list would break later resumeAll() calls
	clearPaused()
end }

parts[#parts + 1] = { "event", function()
	local kept, sources, seen = {}, {}, {}
	local function fields(e)
		local names = {}
		for k in pairs(e) do names[#names + 1] = tostring(k) end
		table.sort(names)
		return table.concat(names, " ")
	end
	local A = timer.performWithDelay(1, function(e)
		kept[1], sources[1] = e, e.source
		check("fields", fields(e))
		check("name", e.name)
		check("time_is_frame_time", e.time == Runtime.getFrameStartTime())
		check("count_one_shot", e.count)
		check("metatable", tostring(getmetatable(e)))
		e.mine = "left by A"
	end)
	local R = timer.performWithDelay(2, function(e)
		seen[#seen + 1] = e
		if e.count == 1 then
			kept[2], sources[2] = e, e.source
			check("extra_field_seen_by_the_next_timer_of_the_frame", e.mine)
		end
	end, 3)
	local object = { timer = function(self, e) kept[3], sources[3] = e, e.source log(tostring(self.id)) end, id = "self_ok" }
	local T = timer.performWithDelay(3, object)
	go(5)
	check("table_listener_gets_self", log:text())
	check("shared_by_the_timers_of_one_frame", kept[1] == kept[2] and kept[2] == kept[3])
	check("source_is_the_handle_during_the_call", sources[1] == A and sources[2] == R and sources[3] == T)
	check("kept_event_after_the_frame.source_is_the_last_that_fired", kept[1].source == T)
	check("kept_event_after_the_frame.count_is_the_last_that_fired", kept[1].count)
	local time = kept[1].time
	go(5)
	go(5)
	check("new_event_in_a_later_frame", seen[2] ~= seen[1] and seen[3] ~= seen[2])
	check("kept_event_in_a_later_frame.source_still_the_same", kept[1].source == T)
	check("kept_event_in_a_later_frame.time_unchanged", kept[1].time == time)
	check("repeating_counts", seen[1].count .. " " .. seen[2].count .. " " .. seen[3].count)
	check("app_can_cancel_through_a_kept_event", select("#", timer.cancel(kept[1].source)))
end }

parts[#parts + 1] = { "tags", function()
	local function new(name, ...) return timer.performWithDelay(20, function() log(name) end, ...) end
	local a = new("late_tag")
	a._tag = "late"
	timer.cancel("late")
	go(30)
	check("tag_set_after_creation_then_cancel", log:text())
	a = new("late_tag")
	a._tag = "late"
	timer.pause("late")
	go(30)
	check("tag_set_after_creation_then_pause", log:text())
	timer.resume("late")
	go(30)
	check("tag_set_after_creation_then_resume", log:text())
	a = new("moved", 1, "old")
	a._tag = "new"
	timer.cancel("old")
	go(30)
	check("retagged_cancel_old_tag", log:text())
	check("default_tag", "[" .. tostring(new("x")._tag) .. "]")
	new("y", "named")
	timer.cancel("")
	go(30)
	check("cancel_empty_tag_cancels_the_untagged", log:text())
	new("tag_third", "only")
	new("tag_fourth", 1, "only")
	new("other", 1, "other")
	timer.cancel("only")
	go(30)
	check("cancel_only", log:text())
	-- the order pause( tag ) leaves in the paused list
	for i, n in ipairs({ "A", "B", "C" }) do timer.performWithDelay(20 + i, function() log(n) end, 1, "z")._name = n end
	timer.pause("z")
	for _, v in ipairs(timer._pausedTimers) do log(v._name) end
	check("paused_list_order_after_pause_tag", log:text())
	timer.cancel("z")
	clearPaused()
end }

parts[#parts + 1] = { "fields", function()
	local function dump(h)
		local names = {}
		for k, v in pairs(h) do
			if type(v) == "number" and (k == "_time" or k == "_pauseTime") then v = "number" elseif type(v) == "function" then v = "function" end
			names[#names + 1] = tostring(k) .. ":" .. tostring(v)
		end
		table.sort(names)
		return table.concat(names, " ")
	end
	local created = now()
	local a = timer.performWithDelay(100, function(e) check("1_one_shot.in_callback", dump(e.source)) end)
	check("1_one_shot.created", dump(a))
	check("1_one_shot.time_is_now_plus_delay", math.abs(a._time - created - 100) < 1)
	go(110)
	check("1_one_shot.finished", dump(a))
	local n = 0
	local r = timer.performWithDelay(100, function(e) n = n + 1 check("2_three.in_callback_" .. n, dump(e.source)) end, 3, "tag")
	check("2_three.created", dump(r))
	local t0 = r._time
	go(110)
	check("2_three.after_1", dump(r))
	check("2_three.time_moved_by_delay", r._time - t0 == 100 or math.abs(r._time - t0 - 100) < 1e-6)
	go(100)
	go(100)
	check("2_three.finished", dump(r))
	r = timer.performWithDelay(100, function() end, 0)
	check("3_forever.created", dump(r))
	timer.pause(r)
	check("3_forever.paused", dump(r))
	timer.resume(r)
	check("3_forever.resumed", dump(r))
	timer.cancel(r)
	check("3_forever.cancelled", dump(r))
	r = timer.performWithDelay(100, function() end, 1)
	check("4_iterations_1.created", dump(r))
	timer.cancel(r)
	r = timer.performWithDelay(20, function() log("fired") end, -1)
	check("5_iterations_minus_1.created", dump(r))
	timer.cancel(r)
	r = timer.performWithDelay(1000, function() log("moved") end)
	r._time = now()
	go(5)
	check("6_app_moves_time_of_the_only_timer.fired", log:text())
	timer.cancel(r)
	local keys = {}
	for k in pairs(timer) do keys[#keys + 1] = k end
	table.sort(keys)
	check("7_timer_module_keys", table.concat(keys, " "))
end }

parts[#parts + 1] = { "replaced_pause", function()
	-- an app may put its own function, which passes on only the handle, in place of timer.pause
	local pause = timer.pause
	timer.pause = function(h) return pause(h) end
	local R, fires = nil, 0
	R = timer.performWithDelay(50, function()
		fires = fires + 1
		if fires == 1 then timer.pause(R) end
	end, 0)
	go(60)
	timer.pauseAll()
	frame()
	timer.resume(R)
	timer.pauseAll()
	sleep(150)
	check("fires_before_and_after_the_second_pauseAll", fires)
	timer.pause = pause
	timer.cancel(R)
	clearPaused()
end }

parts[#parts + 1] = { "frame_listener", function()
	-- the cancelled timers of the earlier parts leave the run list at their due time
	sleep(1100)
	check("start", Runtime:hasEventListener("enterFrame", timer))
	local a = timer.performWithDelay(100, function() end)
	check("one_timer", Runtime:hasEventListener("enterFrame", timer))
	timer.pause(a)
	check("paused", Runtime:hasEventListener("enterFrame", timer))
	timer.resume(a)
	check("resumed", Runtime:hasEventListener("enterFrame", timer))
	timer.cancel(a)
	frame(2)
	check("cancelled_before_due", Runtime:hasEventListener("enterFrame", timer))
	sleep(150)
	check("cancelled_after_due", Runtime:hasEventListener("enterFrame", timer))
end }

-- last: it adds enterFrame listeners of its own that stay
parts[#parts + 1] = { "listener_position", function()
	local function list()
		local names = {}
		for i, v in ipairs(Runtime._tableListeners and Runtime._tableListeners.enterFrame or {}) do
			names[i] = v == timer and "timer" or v == transition and "transition" or v._name or "engine"
		end
		return #names == 0 and "-" or table.concat(names, " ")
	end
	local function app(name)
		local o = { _name = name, enterFrame = function() log(name) end }
		Runtime:addEventListener("enterFrame", o)
		return o
	end
	check("0_start", list())
	timer.performWithDelay(1, function() log("timer") end)
	Runtime:addEventListener("enterFrame", function() log("function") end)
	app("app1")
	check("1_timer_first_then_app1", list())
	block(5)
	frame()
	log:text()
	frame()
	check("1_frame_order", (log:text():gsub(" function$", "")))
	check("2_after_the_run_list_emptied", list())
	timer.performWithDelay(1, function() log("timer") end)
	check("3_new_timer_goes_last", list())
	block(5)
	frame()
	log:text()
	frame()
	check("3_frame_order", (log:text():gsub(" function$", "")))
	app("app2")
	-- one repeating timer alone: the run list empties while it fires, so the library moves behind app3 and app4
	local R = timer.performWithDelay(100, function() log("timer") end, 0)
	app("app3")
	check("4_repeating_alone.before_its_first_fire", list())
	go(110)
	check("4_repeating_alone.after_its_first_fire", list())
	timer.cancel(R)
	sleep(150)
	R = timer.performWithDelay(100, function() log("timer") end, 0)
	local far = timer.performWithDelay(100000, function() end)
	app("app4")
	go(110)
	check("5_repeating_with_another_timer_waiting.after_its_first_fire", list())
	timer.cancel(R)
	sleep(150)
	timer.pause(far)
	check("6_all_paused", list())
	timer.resume(far)
	check("6_resumed", list())
	timer.cancel(far)
	check("7_cancelled_but_not_due", list())
end }

suite.run(function()
	frame()
	for _, p in ipairs(parts) do
		part = p[1]
		timer.allowIterationsWithinFrame = false
		log:text()
		p[2]()
		sleep(150)
	end
end)
