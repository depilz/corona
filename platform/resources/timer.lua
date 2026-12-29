-------------------------------------------------------------------------------
--
-- Corona Labs
--
-- timer.lua
--
-- Code is MIT licensed; see https://www.coronalabs.com/links/code/license
--
-------------------------------------------------------------------------------
local tInsert = table.insert
local tRemove = table.remove
local getTimer = system.getTimer

-- NOTE: timer is assigned to the global var "timer" on startup.
-- This file should follow standard Lua module conventions
local timer = {
	_runlist = {},       -- plain array, decreasing _time; among equal times the newest is last. The last fires next.
	_pausedTimers = {},  -- plain array, in the order they were paused. Apps remove entries from it by hand.
	allowIterationsWithinFrame = false,
}

-- Timers that fired in this frame and wait for its end to go back into the runlist. The slot of a timer taken out
-- is false, so the others keep their order. It is emptied at the start of the next frame, not at the end of this one:
-- until then its order decides the order in which pause( tag ) and pauseAll() pause.
local pending, pendingCount = {}, 0

-- An entry's _removed is nil while it is in the runlist. Out of it, _removed is true, or the index of its slot in
-- pending while it waits there for its re-insertion. No other field is added: it would make every timer bigger.

-- the index where a timer firing at fireTime goes: after those firing later or at the same time
local function insertIndex( runlist, fireTime )
	local low, high = 1, #runlist + 1
	if high == 1 or runlist[high-1]._time >= fireTime then
		return high
	elseif runlist[1]._time < fireTime then
		return 1
	end
	while low < high do
		local middle = ( low + high - ( low + high ) % 2 ) / 2
		if runlist[middle]._time < fireTime then
			high = middle
		else
			low = middle + 1
		end
	end
	return low
end

-- Takes entry out of the runlist. It is looked for by its _time, then in the rest, because an app may have changed the
-- list or the _time by hand.
local function take( list, entry )
	local last = #list
	if list[last] == entry then
		list[last] = nil
		return
	end
	local after = insertIndex( list, entry._time )
	local index = after - 1
	while index > 0 and list[index] ~= entry do
		index = index - 1
	end
	if index == 0 then
		index = last
		while index >= after and list[index] ~= entry do
			index = index - 1
		end
	end
	if list[index] == entry then
		tRemove( list, index )
	end
end

-- _pausedTimers is sorted by _pauseTime. Its own search, because timers paused together share one time: it ends as soon
-- as it meets the entry, then looks through those of the same time, then through the rest, as take() does.
local function removeFromPaused( entry )
	local list, pauseTime = timer._pausedTimers, entry._pauseTime
	local low, high = 1, #list + 1
	while low < high do
		local middle = ( low + high - ( low + high ) % 2 ) / 2
		local v = list[middle]
		if v == entry then
			tRemove( list, middle )
			return
		elseif v._pauseTime > pauseTime then
			high = middle
		else
			low = middle + 1
		end
	end
	for index = low - 1, 1, -1 do
		if list[index] == entry then
			tRemove( list, index )
			return
		end
	end
	for index = #list, low, -1 do
		if list[index] == entry then
			tRemove( list, index )
			return
		end
	end
end

-- drops the entries that match, keeping the order of the others
local function compact( list, field, value )
	local count, kept = #list, 0
	for i = 1, count do
		local v = list[i]
		if v[field] ~= value then
			kept = kept + 1
			list[kept] = v
		end
	end
	for i = count, kept + 1, -1 do
		list[i] = nil
	end
end

local function markPaused( entry )
	local pausedTimers = timer._pausedTimers
	local pauseTime = getTimer()
	pausedTimers[#pausedTimers+1] = entry
	entry._pauseTime = pauseTime
	return pauseTime
end

local function reschedule( entry, fireTime )
	if entry._removed then
		entry._time = fireTime
		timer._insert( timer, entry, fireTime )
	elseif fireTime ~= entry._time then
		-- Paused by its own listener: it went back into the runlist, so move it to its new place.
		local runlist = timer._runlist
		take( runlist, entry )
		entry._time = fireTime
		tInsert( runlist, insertIndex( runlist, fireTime ), entry )
		timer._updateNextTime()
	end
end

function timer.performWithDelay( delay, listener, varA, varB )
	-- varA and varB are optional "iterations" and "tag" parameters.
	local iterations = "number" == type(varA) and varA or nil
	local tag = "string" == type(varA) and varA or "string" == type(varB) and varB or ""

	local entry
	local t = type(listener)
	if "function" == t or ( "table" == t and "function" == type( listener.timer ) ) then
		-- faster to access a local timer var than a global one
		local timer = timer

		local fireTime = getTimer() + delay

		entry = { _listener = listener, _time = fireTime }

		if nil ~= iterations and type(iterations) == "number" then
			-- pre-subtract out one iteration, so for an initial value of...
			--   ...1, it's a no-op b/c we always fire at least once
			--   ...0, it become -1 which we will interpret as forever
			iterations = iterations - 1
			if iterations ~= 0 then
				entry._delay = delay
				entry._iterations = iterations
			end
		end

		entry._count = 1
		entry._tag = tag
		entry._inFrameIterations = timer.allowIterationsWithinFrame

		timer._insert( timer, entry, fireTime )

	end

	return entry
end

-- returns (time left until fire), (number of iterations left)
function timer.cancel( whatToCancel )
	local t = type( whatToCancel )
	if "string" ~= t and "table" ~= t then
		error("timer.cancel(): invalid timerId or tag (table or string expected, got "..t..")", 2)
	end

	if "table" == t then
		-- The runlist keeps it until it is due (or paused); it won't be fired or resumed.
		whatToCancel._cancelled = true
		whatToCancel._expired = true
		if whatToCancel._pauseTime then
			removeFromPaused( whatToCancel )
		end
		-- Information is only returned when a specific timer is cancelled.
		return whatToCancel._time - ( whatToCancel._pauseTime or getTimer() ), ( whatToCancel._iterations or 0 ) + 1
	end

	local runlist = timer._runlist
	for i = 1, #runlist do
		local v = runlist[i]
		if v._tag == whatToCancel then
			v._cancelled = true
			v._expired = true
		end
	end
	for i = 1, pendingCount do
		local v = pending[i]
		if v and v._tag == whatToCancel then
			v._cancelled = true
			v._expired = true
		end
	end
	local pausedTimers = timer._pausedTimers
	for i = 1, #pausedTimers do
		local v = pausedTimers[i]
		if v._tag == whatToCancel then
			v._cancelled = true
			v._expired = true
		end
	end
	compact( pausedTimers, "_tag", whatToCancel )
end

function timer.pause( whatToPause, _pauseAll )
	local t = type( whatToPause )
	if "string" ~= t and "table" ~= t then
		error("timer.pause(): invalid timerId or tag (table or string expected, got "..t..")", 2)
	end

	-- If user is pausing timers using a tag or pauseAll(), then there won't be warning texts and nothing is returned to user.
	if "table" == t then
		if not _pauseAll then
			if whatToPause._expired then
				print( "WARNING: timer.pause( timerId ) cannot pause a timerId that is already expired." )
				return 0
			elseif whatToPause._pauseTime then
				print( "WARNING: timer.pause( timerId ) ignored because timerId is already paused." )
				return 0
			end
		elseif whatToPause._pauseTime or whatToPause._expired then
			-- pauseAll() meets a cancelled timer, or one already paused by its own listener: it only leaves the runlist.
			timer._remove( whatToPause )
			return
		end
		local timeLeft = whatToPause._time - markPaused( whatToPause )
		timer._remove( whatToPause )
		return timeLeft
	end

	for i = pendingCount, 1, -1 do
		local v = pending[i]
		if v and v._tag == whatToPause and not v._expired and not v._pauseTime then
			markPaused( v )
			-- one already back in the runlist leaves it below; one still waiting goes back in at the frame's end, paused
			v._removed = v._removed or true
		end
	end
	local runlist = timer._runlist
	for i = #runlist, 1, -1 do
		local v = runlist[i]
		if v._tag == whatToPause and not v._expired and not v._pauseTime then
			markPaused( v )
			v._removed = true
		end
	end
	compact( runlist, "_removed", true )
	timer._updateNextTime()
end

function timer.resume( whatToResume, _resumeAll )
	local t = type( whatToResume )
	if "string" ~= t and "table" ~= t then
		error("timer.resume(): invalid timerId or tag (table or string expected, got "..t..")", 2)
	end

	-- If user is resuming timers using a tag or resumeAll(), then there won't be warning texts and nothing is returned to user.
	if "table" == t then
		if whatToResume._expired then
			if not _resumeAll then
				print( "WARNING: timer.resume( timerId ) cannot resume a timerId that is already expired." )
				return 0
			end
			return
		elseif not whatToResume._pauseTime then
			if not _resumeAll then
				print( "WARNING: timer.resume( timerId ) ignored because timerId was not paused." )
				return 0
			end
			return
		end
		local timeLeft = whatToResume._time - whatToResume._pauseTime
		-- resumeAll() resumes from the end of the paused list: the common case goes without a search or a helper
		local pausedTimers = timer._pausedTimers
		local last = #pausedTimers
		if pausedTimers[last] == whatToResume then
			pausedTimers[last] = nil
		else
			removeFromPaused( whatToResume )
		end
		whatToResume._pauseTime = nil
		local fireTime = getTimer() + timeLeft
		if whatToResume._removed then
			whatToResume._time = fireTime
			timer._insert( timer, whatToResume, fireTime )
		else
			reschedule( whatToResume, fireTime )
		end
		return timeLeft
	end

	local pausedTimers = timer._pausedTimers
	local resumed = false
	for i = #pausedTimers, 1, -1 do
		local v = pausedTimers[i]
		if v._tag == whatToResume and not v._expired and v._pauseTime then
			local fireTime = getTimer() + ( v._time - v._pauseTime )
			v._pauseTime = nil
			resumed = true
			reschedule( v, fireTime )
		end
	end
	if resumed then
		compact( pausedTimers, "_pauseTime", nil )
	end
end

function timer.pauseAll()
	-- A timer that fired in the last frame is still in pending, and is paused in its turn there: false marks it.
	for i = 1, pendingCount do
		local v = pending[i]
		if v and v._removed == nil then
			v._removed = false
		end
	end
	local runlist = timer._runlist
	for i = #runlist, 1, -1 do
		if runlist[i]._removed == nil then
			timer.pause( runlist[i], true )
		end
	end
	for i = pendingCount, 1, -1 do
		local v = pending[i]
		if v then
			-- unmarked here, not by pause(): an app may have replaced timer.pause
			v._removed = v._removed or nil
			timer.pause( v, true )
		end
	end
end

function timer.resumeAll()
	local pausedTimers = timer._pausedTimers
	for i = #pausedTimers, 1, -1 do
		timer.resume( pausedTimers[i], true )
	end
end

function timer.cancelAll()
	local runlist = timer._runlist
	for i = #runlist, 1, -1 do
		timer.cancel( runlist[i] )
	end
	local pausedTimers = timer._pausedTimers
	for i = #pausedTimers, 1, -1 do
		timer.cancel( pausedTimers[i] )
	end
	for i = pendingCount, 1, -1 do
		if pending[i] then
			timer.cancel( pending[i] )
		end
	end
end

function timer._updateNextTime()
	local runlist = timer._runlist

	if #runlist > 0 then
		if timer._nextTime == nil then
			Runtime:addEventListener( "enterFrame", timer )
		end
		timer._nextTime = runlist[#runlist]._time
	else
		timer._nextTime = nil
		Runtime:removeEventListener( "enterFrame", timer )
	end
end

function timer._insert( timer, entry, fireTime )
	-- A timer paused and resumed while it waits for its re-insertion is not inserted twice.
	local slot = entry._removed
	if slot and slot ~= true then
		pending[slot] = false
	end

	local runlist = timer._runlist
	tInsert( runlist, insertIndex( runlist, fireTime ), entry )
	entry._removed = nil

	-- last element is the always the next to fire
	-- cache its fire time
	timer._updateNextTime()
end

function timer._remove( entry )
	if not entry._removed then
		entry._removed = true
		take( timer._runlist, entry )
	end

	timer._updateNextTime()

	return entry
end

function timer:enterFrame( event )
	-- faster to access a local timer var than a global one
	local timer = timer

	-- Clean up the table on every frame
	for i = 1, pendingCount do
		local entry = pending[i]
		if entry and entry._removed then
			entry._removed = true
		end
		pending[i] = nil
	end
	pendingCount = 0

	local runlist = timer._runlist
	local currentTime = event.time
	local timerEvent

	-- fire all expired timers; a listener may leave the runlist empty, and then there is no next time
	while timer._nextTime and currentTime >= timer._nextTime do
		local last = #runlist
		if last == 0 then
			break -- an app emptied the runlist by hand
		end
		local entry = runlist[last]
		runlist[last] = nil
		entry._removed = true
		timer._updateNextTime()

		-- cancelled and paused timers can be in the runlist: they leave it here without being fired
		if not entry._expired and not entry._cancelled and not entry._pauseTime then
			local iterations = entry._iterations

			-- one table for all that fire in this frame; never reused in another, a listener may keep it
			timerEvent = timerEvent or { name="timer", time=currentTime }
			timerEvent.source = entry
			local count = entry._count
			if count then
				timerEvent.count = count
				entry._count = count + 1
			end

			local listener = entry._listener
			if type( listener ) == "function" then
				listener( timerEvent )
			else
				-- must be a table b/c we only add when type is table or function
				local method = listener.timer
				method( listener, timerEvent )
			end

			if iterations then

				if iterations == 0 then
					entry._iterations = nil
					entry._delay = nil

					-- We need to expire the entry here if we don't want the extra trigger [Alex]
					entry._expired = true
					if entry._pauseTime then
						removeFromPaused( entry )
					end
				else
					if iterations > 0 then
						entry._iterations = iterations - 1
					end

					-- its listener may have paused and resumed it, which put it back into the runlist
					if not entry._removed then
						timer._remove( entry )
					end

					local fireTime = entry._time + entry._delay
					entry._time = fireTime
					if entry._inFrameIterations then
						timer._insert( timer, entry, fireTime )
					else
						pendingCount = pendingCount + 1
						pending[pendingCount] = entry
						entry._removed = pendingCount
					end
				end
			else
				-- mark timer entry so we know it's finished
				entry._expired = true
				if entry._pauseTime then
					removeFromPaused( entry )
				end
			end
		end
	end

	runlist = timer._runlist -- a listener may have put another table there
	for i = 1, pendingCount do
		local entry = pending[i]
		if entry and entry._removed == i then
			-- it stays in pending until the next frame
			entry._removed = nil
			tInsert( runlist, insertIndex( runlist, entry._time ), entry )
		end
	end
	if pendingCount > 0 then
		timer._updateNextTime()
	end
end

return timer
