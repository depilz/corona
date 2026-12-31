-- LuaFileSystem on names outside ASCII: every function that takes a path, on the same steps for each name. Error texts
-- and results are printed as they are, with the work folder as ROOT and "\" as "/".
local suite = require("harness")
local lfs = require("lfs")

local WINDOWS = package.config:sub(1, 1) == "\\"
local ROOT = system.pathForFile("", system.TemporaryDirectory) .. "/lfs-paths"
local NAMES = {
	{ "ascii", "plain" },
	{ "space", "two words" },
	{ "latin", "\195\145and\195\186 caf\195\169" }, -- in the Western code page
	{ "greek", "\206\177\206\178\206\179" }, -- outside it
	{ "cjk", "\230\151\165\230\156\172\232\170\158" },
	{ "emoji", "face \240\159\152\128" }, -- two UTF-16 units
	{ "combining", "e\204\129" }, -- e and an accent, not joined into one letter
}
-- 1.9.0 keeps every function of 1.5.0; a function that goes missing must show here.
local FUNCTIONS = { "attributes", "chdir", "currentdir", "dir", "link", "lock", "lock_dir", "mkdir", "rmdir", "setmode",
	"symlinkattributes", "touch", "unlock" }

local function normalized(value)
	if type(value) == "string" then
		value = value:gsub("\\", "/")
		local from, to = value:lower():find(ROOT:gsub("\\", "/"):lower(), 1, true)
		while from do
			value = value:sub(1, from - 1) .. "ROOT" .. value:sub(to + 1)
			from, to = value:lower():find(ROOT:gsub("\\", "/"):lower(), 1, true)
		end
		return value
	elseif type(value) == "table" or type(value) == "userdata" or type(value) == "function" then
		return type(value)
	end
	return value
end

local function results(name, ...)
	suite.check(name .. ".count", select("#", ...))
	for i = 1, select("#", ...) do
		suite.check(name .. "." .. i, normalized((select(i, ...))))
	end
end

local function listing(folder)
	local names = {}
	for name in lfs.dir(folder) do
		names[#names + 1] = name
	end
	table.sort(names)
	return table.concat(names, "|")
end

local function removeTree(folder)
	if lfs.attributes(folder, "mode") ~= "directory" then
		os.remove(folder)
		return
	end
	local names = {}
	for name in lfs.dir(folder) do
		if name ~= "." and name ~= ".." then
			names[#names + 1] = name
		end
	end
	for _, name in ipairs(names) do
		removeTree(folder .. "/" .. name)
	end
	lfs.rmdir(folder)
end

local function checkName(label, name)
	local folder = ROOT .. "/" .. name
	local file = folder .. "/" .. name .. ".txt"
	local function check(what, ...)
		results(label .. "." .. what, ...)
	end

	check("mkdir", pcall(lfs.mkdir, folder))
	check("mkdir.again", pcall(lfs.mkdir, folder))
	check("mkdir.noParent", pcall(lfs.mkdir, ROOT .. "/none/" .. name))
	check("folder.mode", pcall(lfs.attributes, folder, "mode"))

	local handle, message = io.open(file, "wb")
	suite.check(label .. ".io.open", handle ~= nil or message)
	if handle then
		handle:write("0123456789")
		handle:close()
	end
	check("file.mode", pcall(lfs.attributes, file, "mode"))
	check("file.size", pcall(lfs.attributes, file, "size"))
	check("file.symlinkattributes.mode", pcall(lfs.symlinkattributes, file, "mode"))
	check("file.symlinkattributes.size", pcall(lfs.symlinkattributes, file, "size"))
	-- dir gives back the bytes it was asked with: the name as a string, not its look.
	local ok, names = pcall(listing, folder)
	suite.check(label .. ".dir", ok and names == ".|..|" .. name .. ".txt" or normalized(names))
	local listed, parents = pcall(listing, ROOT)
	suite.check(label .. ".dir.parent", listed and parents == ".|..|" .. name or normalized(parents))

	-- A touch that fails leaves the times the file was made with. They differ at every run, so "unchanged" stands for them.
	local made = { modification = lfs.attributes(file, "modification"), access = lfs.attributes(file, "access") }
	local function checkTime(which, ok, value, ...)
		check("touch." .. which, ok, value ~= nil and value == made[which] and "unchanged" or value, ...)
	end
	check("touch", pcall(lfs.touch, file, 1000000001, 1000000003))
	checkTime("modification", pcall(lfs.attributes, file, "modification"))
	checkTime("access", pcall(lfs.attributes, file, "access"))
	check("touch.now", pcall(lfs.touch, file))
	suite.check(label .. ".touch.now.isNow", math.abs((lfs.attributes(file, "modification") or 0) - os.time()) <= 5)

	local locked, lock = pcall(lfs.lock_dir, folder)
	suite.check(label .. ".lock_dir", locked and type(lock) or normalized(lock))
	if locked and lock then
		suite.check(label .. ".lock_dir.file", lfs.symlinkattributes(folder .. "/lockfile.lfs", "mode") ~= nil)
		check("lock_dir.again", pcall(lfs.lock_dir, folder))
		lock:free()
		-- 1.5.0 closes a freed lock's handle once more when it is collected: now, before another file has that handle.
		lock = nil
		collectgarbage()
		suite.check(label .. ".lock_dir.freed", lfs.symlinkattributes(folder .. "/lockfile.lfs", "mode") == nil)
	end

	local before = lfs.currentdir()
	check("chdir", pcall(lfs.chdir, folder))
	suite.check(label .. ".currentdir", normalized(lfs.currentdir()):match("([^/]*)$") == name)
	check("relative.size", pcall(lfs.attributes, name .. ".txt", "size"))
	lfs.chdir(before)
	suite.check(label .. ".chdir.back", lfs.currentdir() == before)

	check("missing.attributes", pcall(lfs.attributes, folder .. "/none", "mode"))
	check("missing.chdir", pcall(lfs.chdir, folder .. "/none"))
	check("missing.rmdir", pcall(lfs.rmdir, folder .. "/none"))
	check("missing.touch", pcall(lfs.touch, folder .. "/none"))
	check("missing.lock_dir", pcall(lfs.lock_dir, folder .. "/none"))
	local opened, iterate, state = pcall(lfs.dir, folder .. "/none")
	suite.check(label .. ".missing.dir", opened or normalized(iterate))
	if opened then
		check("missing.dir.first", pcall(iterate, state))
	end
	check("link", pcall(lfs.link, file, folder .. "/link"))
	os.remove(folder .. "/link")

	check("rmdir.notEmpty", pcall(lfs.rmdir, folder))
	check("rmdir.file", pcall(lfs.rmdir, file))
	suite.check(label .. ".os.remove", os.remove(file))
	check("rmdir", pcall(lfs.rmdir, folder))
	suite.check(label .. ".gone", lfs.attributes(folder, "mode") == nil)
	removeTree(folder)
end

local function checkHandles()
	local file = ROOT .. "/handle"
	local handle = assert(io.open(file, "w+b"))
	handle:write("0123456789")
	handle:flush()
	results("lock.write", pcall(lfs.lock, handle, "w"))
	results("lock.unlock", pcall(lfs.unlock, handle))
	results("lock.range", pcall(lfs.lock, handle, "w", 2, 3))
	results("lock.range.unlock", pcall(lfs.unlock, handle, 2, 3))
	results("lock.badMode", pcall(lfs.lock, handle, "x"))
	results("lock.notAFile", pcall(lfs.lock, {}, "w"))
	results("setmode.text", pcall(lfs.setmode, handle, "text"))
	handle:seek("end")
	handle:write("\n")
	handle:flush() -- a line end still in the buffer would be written in the next mode
	results("setmode.binary", pcall(lfs.setmode, handle, "binary"))
	handle:write("\n")
	results("setmode.bad", pcall(lfs.setmode, handle, "other"))
	handle:close()
	-- In text mode Windows writes a line end as two bytes: 10 + 2 + 1 there, 10 + 1 + 1 elsewhere.
	suite.check("setmode.size", lfs.attributes(file, "size") == (WINDOWS and 13 or 12))
	os.remove(file)
end

local function checkAttributes()
	local file = ROOT .. "/file"
	local handle = assert(io.open(file, "wb"))
	handle:write("x")
	handle:close()
	local keys = {}
	for key in pairs(lfs.attributes(file)) do
		keys[#keys + 1] = key
	end
	table.sort(keys)
	suite.check("attributes.keys", table.concat(keys, " "))
	results("attributes.badName", pcall(lfs.attributes, file, "zzz"))
	-- A folder named with its closing separator, and a drive's root.
	results("attributes.closingSlash", pcall(lfs.attributes, ROOT .. "/", "mode"))
	if WINDOWS then
		results("attributes.closingBackslash", pcall(lfs.attributes, ROOT .. "\\", "mode"))
		results("attributes.drive", pcall(lfs.attributes, "C:\\", "mode"))
		results("attributes.driveNoSlash", pcall(lfs.attributes, "C:", "mode"))
		results("dir.long", pcall(lfs.dir, ROOT .. "/" .. ("x"):rep(300)))
	end
	os.remove(file)
end

-- Each section runs on its own: an error in one is its ".completed" value, and the others still run.
local function section(name, body, ...)
	local ok, err = pcall(body, ...)
	suite.check(name .. ".completed", ok or tostring(err):gsub("^.*:%d+: ", ""))
end

suite.run(function()
	removeTree(ROOT)
	assert(lfs.mkdir(ROOT))
	suite.check("version", lfs._VERSION)
	for _, name in ipairs(FUNCTIONS) do
		suite.check("function." .. name, type(lfs[name]))
	end
	for _, entry in ipairs(NAMES) do
		section(entry[1], checkName, entry[1], entry[2])
	end
	section("handles", checkHandles)
	section("attributes", checkAttributes)
	-- A path that is not UTF-8. What matters is an answer and no crash.
	suite.check("notUtf8.returned", (pcall(lfs.attributes, ROOT .. "/\255\254", "mode")))
	for _ = 1, 3000 do
		for _ in lfs.dir(ROOT) do
			break
		end
	end
	suite.check("dir.abandoned", true)
	collectgarbage()
	results("removed", lfs.rmdir(ROOT))
end)
