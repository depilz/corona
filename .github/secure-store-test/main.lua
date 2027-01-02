-- system.setSecureItem, system.getSecureItem and system.deleteSecureItem: argument checks, and the outcomes of a
-- platform without a secure store or of one with a store. Prints one FAIL line per failed check, then
-- "secure-store-test: PASS" or "secure-store-test: FAIL", and exits 0 or 1. It never prints a value; run.sh checks
-- that no value reached the output.
--
-- With a store (mode.hasStore), a phase chosen by the launch URL "securestore-test:<phase>" runs instead of the
-- round trip, so a driver can check the item "persist" across restarts, updates and damage:
--   write    stores it              check    reads it back
--   corrupt  damages its file (Android), expects failed reads, then stores it again and reads it back
--   keyGone  run after the key was removed and the file kept: expects a failed read, then stores it again
--   clean    deletes it
-- A phase leaves the app running, so the driver can kill it hard.

-- Every value below contains this marker, so run.sh can tell whether one reached the output.
local MARKER = "SECURE-STORE-TEST-VALUE"

local launchArgs = ...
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
local hasStore = hasMode and mode.hasStore
local phase = launchArgs and launchArgs.url and launchArgs.url:match("^securestore%-test:(%a+)$") or "roundtrip"

for _, name in ipairs({ "setSecureItem", "getSecureItem", "deleteSecureItem" }) do
	if type(system[name]) ~= "function" then
		fail("present." .. name, "system." .. name .. " is " .. type(system[name]))
	end
end
local set, get, delete = system.setSecureItem, system.getSecureItem, system.deleteSecureItem

-- Checks that fn returns nil and a message, which must not hold a value.
local function expectFailedRead(label, fn)
	local results = values(fn())
	if results.n ~= 2 or results[1] ~= nil or type(results[2]) ~= "string" then
		fail(label, "got " .. describe(unpack(results, 1, results.n)) .. ", expected nil and a message")
	elseif results[2]:find(MARKER, 1, true) then
		fail(label, "the message holds the value")
	else
		print("INFO " .. label .. ": " .. results[2])
	end
end

-- The file of an item on Android: <app data>/no_backup/securestore/<name>.item. Documents is <app data>/app_data.
local function androidItemPath(name)
	return system.pathForFile("", system.DocumentsDirectory) .. "/../no_backup/securestore/" .. name .. ".item"
end

local value = MARKER .. "\0with a NUL\nand a second line"
local persistValue = MARKER .. "\0persists\255"

local function runPhase()
	local stored = values(true)
	local function storeAgain(label)
		expect(label .. ".set", stored, function() return set("persist", persistValue) end)
		expect(label .. ".get", values(persistValue), function() return get("persist") end)
	end
	if phase == "write" then
		storeAgain("write")
		if system.getInfo("platform") == "android" then
			local file = io.open(androidItemPath("persist"), "rb")
			if not file then
				fail("write.file", "no item file in the no-backup folder")
			else
				local bytes = file:read("*a")
				file:close()
				if bytes:find(MARKER, 1, true) then
					fail("write.file", "the item file holds the value in clear")
				end
			end
		end
	elseif phase == "check" then
		expect("check.get", values(persistValue), function() return get("persist") end)
	elseif phase == "corrupt" then
		local path = androidItemPath("persist")
		local file = io.open(path, "rb")
		local bytes = file and file:read("*a")
		if file then file:close() end
		if not bytes or #bytes < 20 then
			fail("corrupt.file", "no item file to damage")
			return
		end
		-- One changed byte, a truncated file and an empty file are each a failed read, never "none".
		for label, damaged in pairs({
			changed = bytes:sub(1, 15) .. string.char((bytes:byte(16) + 1) % 256) .. bytes:sub(17),
			truncated = bytes:sub(1, 20),
			empty = "",
		}) do
			file = io.open(path, "wb")
			file:write(damaged)
			file:close()
			expectFailedRead("corrupt." .. label, function() return get("persist") end)
		end
		storeAgain("corrupt.recover")
	elseif phase == "keyGone" then
		expectFailedRead("keyGone.get", function() return get("persist") end)
		storeAgain("keyGone.recover")
	elseif phase == "clean" then
		expect("clean.delete", stored, function() return delete("persist") end)
		expect("clean.get", values(nil), function() return get("persist") end)
	else
		fail("phase", "unknown phase " .. phase)
	end
end

if failures == 0 and hasStore and phase ~= "roundtrip" then
	runPhase()
elseif failures == 0 and hasStore then
	local stored = values(true)
	local none = values(nil)

	-- Nothing stored is a single nil, and deleting a missing item succeeds.
	expect("store.cleanStart", stored, function() return delete("token") end)
	expect("store.none", none, function() return get("token") end)
	expect("store.deleteMissing", stored, function() return delete("token") end)

	-- Any bytes survive, NUL included; a set replaces the earlier value.
	expect("store.set", stored, function() return set("token", value) end)
	expect("store.get", values(value), function() return get("token") end)
	local other = MARKER .. "\0\1\2\255 other"
	expect("store.replace", stored, function() return set("token", other) end)
	expect("store.replaced", values(other), function() return get("token") end)
	expect("store.empty", stored, function() return set("token", "") end)
	expect("store.emptyGet", values(""), function() return get("token") end)
	local largest = MARKER .. string.rep("x", 64 * 1024 - #MARKER - 1) .. "\0"
	expect("store.max", stored, function() return set("token", largest) end)
	expect("store.maxGet", values(largest), function() return get("token") end)

	-- A value over 64 KiB changes nothing.
	expect("store.tooLarge", values(false, "value too large"), function()
		return set("token", MARKER .. string.rep("x", 64 * 1024 + 1 - #MARKER))
	end)
	expect("store.tooLargeKept", values(largest), function() return get("token") end)
	expect("store.moves", stored, function() return set("token", value, { movesToNewDevice = true }) end)
	expect("store.movesGet", values(value), function() return get("token") end)

	-- Items are independent, and every valid name works, "." and ".." included.
	for label, name in pairs({
		one = "a",
		longest = string.rep("n", 128),
		every = "AZaz09._-",
		dot = ".",
		dots = "..",
	}) do
		local own = MARKER .. "\0" .. label
		expect("name." .. label .. ".set", stored, function() return set(name, own) end)
		expect("name." .. label .. ".get", values(own), function() return get(name) end)
		expect("name." .. label .. ".delete", stored, function() return delete(name) end)
		expect("name." .. label .. ".gone", none, function() return get(name) end)
	end
	expect("store.untouched", values(value), function() return get("token") end)
	expect("store.delete", stored, function() return delete("token") end)
	expect("store.deleted", none, function() return get("token") end)
end

if failures == 0 then
	local unsupportedSet = values(false, "unsupported")
	local unsupportedGet = values(nil, "unsupported")

	-- No store here: valid calls answer exactly "unsupported".
	if not hasStore then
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
if phase == "roundtrip" then
	os.exit(failures == 0 and 0 or 1)
end
