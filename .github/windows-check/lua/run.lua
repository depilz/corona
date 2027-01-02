-- Runs one case outside the Simulator, in any program that can run a Lua file:
--
--     <program> run.lua <case.lua> <case name> <libraries> <work folder> <result file> [case argument...]
--
-- <libraries> says where require finds the compiled libraries:
--     built-in          the program registered them (check-lua.exe)
--     global            the program opened them as globals (CoronaBuilder.exe opens lfs)
--     folder:<path>     <name>.dll in that folder (lua.exe with lfs.dll)
--     dll:<file>        exported by one DLL as luaopen_<name> (CoronaLabs.Corona.Native.dll)
--
-- A case gets the Lua API suite's own harness module, so the suite's library cases run here unchanged; the parts of
-- the engine they touch (system.pathForFile, timer.performWithDelay, Runtime, audio.setVolume) are stood in for below.
-- Every SUITE line goes to the result file and to stdout: a program may send print elsewhere.
local casePath, caseName, libraries, work, resultPath = ...
local caseArguments = { select(6, ...) }

local result = assert(io.open(resultPath, "wb"))
local finished = false
local function emit(line)
	finished = finished or line:find("^DONE") ~= nil
	result:write(line, "\n")
	result:flush()
	io.stdout:write(line, "\n")
end
function print(...)
	local values = {}
	for i = 1, select("#", ...) do
		values[i] = tostring((select(i, ...)))
	end
	emit(table.concat(values, "\t"))
end

local kind, place = libraries:match("^([^:]+):?(.*)$")
if kind == "folder" then
	package.cpath = place .. "\\?.dll;" .. place .. "/?.so"
elseif kind == "dll" then
	for _, name in ipairs({ "lfs", "lsqlite3" }) do
		package.preload[name] = function(...)
			local open = assert(package.loadlib(place, "luaopen_" .. name))
			return open(...)
		end
	end
elseif kind == "global" then
	for _, name in ipairs({ "lfs" }) do
		package.preload[name] = function()
			return assert(rawget(_G, name), name .. " is not a global here")
		end
	end
elseif kind ~= "built-in" then
	error("unknown libraries: " .. libraries)
end

system = {
	TemporaryDirectory = work,
	pathForFile = function(name, folder)
		return name == "" and folder or folder .. "/" .. name
	end,
}
audio = { setVolume = function() end }

local errorListener
Runtime = {
	addEventListener = function(_, name, listener)
		if name == "unhandledError" then
			errorListener = listener
		end
	end,
}

-- The engine runs a full collection after a listener's error, outside any protected call; a Lua file cannot leave the
-- protected call that runs it, so here the collection is only made at the same moment.
local pending = {}
timer = {
	performWithDelay = function(delay, listener)
		pending[#pending + 1] = { at = os.clock() + delay / 1000, listener = listener }
	end,
}
local function runTimers()
	while #pending > 0 do
		local first = 1
		for i, entry in ipairs(pending) do
			if entry.at < pending[first].at then
				first = i
			end
		end
		if os.clock() >= pending[first].at then
			local ok, err = pcall(table.remove(pending, first).listener, {})
			if not ok then
				collectgarbage()
				if type(err) == "string" and errorListener then
					errorListener({ errorMessage = err })
				end
			end
		end
	end
end

local folder = casePath:match("^(.*)[/\\]") or "."
package.preload.harness = function()
	return dofile(caseArguments.harness or folder .. "/harness.lua")
end
for i, argument in ipairs(caseArguments) do
	local name, value = argument:match("^(%w+)=(.*)$")
	if name then
		caseArguments[name] = value
	end
end
package.preload.suite_env = function()
	return { case = caseName, host = "127.0.0.1", port = tonumber(caseArguments.port) or 0 }
end

-- plant=yes makes the first CHECK line wrong: the runner uses it to see that a wrong answer is noticed.
if caseArguments.plant == "yes" then
	local original = emit
	emit = function(line)
		if line:find("^SUITE CHECK") or line:find("^CHECK") then
			emit = original
			line = line .. "-planted"
		end
		original(line)
	end
end

CASE_ARGUMENTS = caseArguments
local case, message = loadfile(casePath)
if not case then
	emit("SUITE INFO error: " .. message)
	os.exit(1)
end
local ok, err = pcall(case, work)
if not ok then
	emit("SUITE INFO error: " .. tostring(err))
	os.exit(1)
end
runTimers()
-- A case of the plain kind (CHECK lines and DONE, no harness) returns here; a harness case has already ended the program.
if finished then
	os.exit(0)
end
emit("SUITE INFO error: the case ended without its DONE line")
os.exit(1)
