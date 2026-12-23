-- system.setSecureItem, system.getSecureItem and system.deleteSecureItem: argument checks and the outcomes a
-- platform without a secure store gives. Prints one FAIL line per failed check, then "secure-store-test: PASS"
-- or "secure-store-test: FAIL", and exits 0 or 1. It never prints a value; run.sh checks that no value reached
-- the output.

-- Every value below contains this marker, so run.sh can tell whether one reached the output.
local MARKER = "SECURE-STORE-TEST-VALUE"

local failures = 0

local function fail(label, detail)
	failures = failures + 1
	print("FAIL " .. label .. ": " .. detail)
end

-- Describes results without their values: a string result shows only its length.
local function describe(...)
	local parts = { "n=" .. select("#", ...) }
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if type(v) == "string" and v:find(MARKER, 1, true) then
			parts[#parts + 1] = "string#" .. #v
		else
			parts[#parts + 1] = type(v) .. ":" .. tostring(v)
		end
	end
	return table.concat(parts, " ")
end

local function values(...)
	return { n = select("#", ...), ... }
end

-- Checks that fn returns exactly the expected values.
local function expect(label, expected, fn)
	local ok, results = pcall(function() return values(fn()) end)
	if not ok then
		local err = tostring(results)
		fail(label, "raised " .. (err:find(MARKER, 1, true) and "an error holding the value" or err))
		return
	end
	local same = results.n == expected.n
	for i = 1, expected.n do
		same = same and results[i] == expected[i]
	end
	if not same then
		fail(label, "got " .. describe(unpack(results, 1, results.n)) .. ", expected " .. describe(unpack(expected, 1, expected.n)))
	end
end

-- Checks that fn raises an error that does not hold a value.
local function expectRaise(label, fn)
	local ok, err = pcall(fn)
	if ok then
		fail(label, "did not raise")
	elseif tostring(err):find(MARKER, 1, true) then
		fail(label, "raised an error holding the value")
	end
end

-- run.sh writes mode.lua next to a copy of this file. Without it, every check runs.
local hasMode, mode = pcall(require, "mode")
local checksRaises = not hasMode or mode.checksRaises

for _, name in ipairs({ "setSecureItem", "getSecureItem", "deleteSecureItem" }) do
	if type(system[name]) ~= "function" then
		fail("present." .. name, "system." .. name .. " is " .. type(system[name]))
	end
end
local set, get, delete = system.setSecureItem, system.getSecureItem, system.deleteSecureItem

if failures == 0 then
	local value = MARKER .. "\0with a NUL\nand a second line"
	local unsupportedSet = values(false, "unsupported")
	local unsupportedGet = values(nil, "unsupported")

	-- No store here: valid calls answer exactly "unsupported".
	expect("set", unsupportedSet, function() return set("token", value) end)
	expect("set.empty", unsupportedSet, function() return set("token", "") end)
	expect("set.moves", unsupportedSet, function() return set("token", value, { movesToNewDevice = true }) end)
	expect("set.optionsEmpty", unsupportedSet, function() return set("token", value, {}) end)
	expect("set.optionsNil", unsupportedSet, function() return set("token", value, nil) end)
	expect("set.max", unsupportedSet, function() return set("token", MARKER .. string.rep("x", 64 * 1024 - #MARKER)) end)
	expect("get", unsupportedGet, function() return get("token") end)
	expect("delete", unsupportedSet, function() return delete("token") end)

	-- Valid names: 1 to 128 characters of letters, digits, '.', '_' and '-'.
	for label, name in pairs({
		one = "a",
		longest = string.rep("n", 128),
		every = "AZaz09._-",
		dots = "..",
	}) do
		expect("name." .. label .. ".set", unsupportedSet, function() return set(name, value) end)
		expect("name." .. label .. ".get", unsupportedGet, function() return get(name) end)
		expect("name." .. label .. ".delete", unsupportedSet, function() return delete(name) end)
	end

	-- Invalid names and a value over 64 KiB return an error before reaching the platform.
	local invalidSet = values(false, "invalid name")
	local invalidGet = values(nil, "invalid name")
	for label, name in pairs({
		empty = "",
		tooLong = string.rep("n", 129),
		slash = "a/b",
		parent = "../token",
		space = "a b",
		newline = "a\nb",
		nul = "a\0b",
		nonAscii = "caf\195\169",
		highByte = "a\255",
	}) do
		expect("invalid." .. label .. ".set", invalidSet, function() return set(name, value) end)
		expect("invalid." .. label .. ".get", invalidGet, function() return get(name) end)
		expect("invalid." .. label .. ".delete", invalidSet, function() return delete(name) end)
	end
	expect("set.tooLarge", values(false, "value too large"), function()
		return set("token", MARKER .. string.rep("x", 64 * 1024 + 1 - #MARKER))
	end)

	-- Wrong argument types raise.
	if checksRaises then
		expectRaise("raise.set.nameNumber", function() set(42, value) end)
		expectRaise("raise.set.nameNil", function() set(nil, value) end)
		expectRaise("raise.set.nameTable", function() set({}, value) end)
		expectRaise("raise.set.valueNumber", function() set("token", 42) end)
		expectRaise("raise.set.valueNil", function() set("token") end)
		expectRaise("raise.set.valueTable", function() set("token", { MARKER }) end)
		expectRaise("raise.set.optionsString", function() set("token", value, MARKER) end)
		expectRaise("raise.set.movesString", function() set("token", value, { movesToNewDevice = MARKER }) end)
		expectRaise("raise.set.invalidNameNumberValue", function() set("a/b", 42) end)
		expectRaise("raise.get.nameNumber", function() get(42) end)
		expectRaise("raise.get.nameNone", function() get() end)
		expectRaise("raise.delete.nameNumber", function() delete(42) end)
		expectRaise("raise.delete.nameBoolean", function() delete(true) end)
	else
		print("UNTESTED raise checks: an error raised inside an engine function aborts this build")
	end
end

print("secure-store-test: " .. (failures == 0 and "PASS" or "FAIL"))
io.stdout:flush()
os.exit(failures == 0 and 0 or 1)
