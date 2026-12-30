-- LuaFileSystem: the results, errors and side effects of each function, on files in the temporary folder.
-- Paths are printed as ROOT/..., and values that differ by machine (inode, owner, block size) only as comparisons.
local suite = require("harness")
local lfs = require("lfs")

local ROOT = system.pathForFile("", system.TemporaryDirectory):gsub("/+$", "") .. "/lfs-case"
local EVERY_NAME = { "mode", "dev", "ino", "nlink", "uid", "gid", "rdev", "access", "modification", "change", "size",
	"permissions", "blocks", "blksize" }

local function path(name)
	return ROOT .. "/" .. name
end

local function normalized(value)
	if type(value) == "string" then
		return (value:gsub(ROOT:gsub("%p", "%%%0"), "ROOT"))
	elseif type(value) == "table" or type(value) == "userdata" or type(value) == "function" then
		return type(value)
	end
	return value
end

-- Prints how many values a call returned, and each one.
local function checkResults(name, ...)
	local count = select("#", ...)
	suite.check(name .. ".count", count)
	for i = 1, count do
		suite.check(name .. "." .. i, normalized((select(i, ...))))
	end
end

local function write(name, text)
	local file = assert(io.open(path(name), "w"))
	file:write(text)
	file:close()
end

local function removeTree(folder)
	if lfs.symlinkattributes(folder, "mode") ~= "directory" then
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

local function sortedKeys(t)
	local keys = {}
	for key in pairs(t) do
		keys[#keys + 1] = tostring(key)
	end
	table.sort(keys)
	return table.concat(keys, " ")
end

local function listing(folder)
	local names = {}
	for name in lfs.dir(folder) do
		names[#names + 1] = name
	end
	table.sort(names)
	return table.concat(names, " ")
end

local function checkModule()
	suite.check("version", lfs._VERSION)
	suite.check("copyright.type", type(lfs._COPYRIGHT))
	suite.check("global", rawget(_G, "lfs") == lfs)
	suite.check("fields", sortedKeys(lfs))
end

local function checkFolders()
	checkResults("mkdir", lfs.mkdir(path("folder")))
	checkResults("mkdir.exists", lfs.mkdir(path("folder")))
	checkResults("mkdir.noParent", lfs.mkdir(path("missing/folder")))
	checkResults("mkdir.nonAscii", lfs.mkdir(path("folder/\195\145and\195\186 \230\151\165")))
	write("folder/a.txt", "a")
	write("folder/b.txt", "b")

	suite.check("dir.names", listing(path("folder")))
	checkResults("dir.missing", pcall(lfs.dir, path("missing")))
	checkResults("dir.file", pcall(lfs.dir, path("folder/a.txt")))
	checkResults("dir.returns", lfs.dir(path("folder")))
	local iterate, state = lfs.dir(path("folder"))
	while iterate(state) do end
	checkResults("dir.afterEnd", pcall(iterate, state))
	iterate, state = lfs.dir(path("folder"))
	suite.check("dir.next.type", type(state:next()))
	checkResults("dir.close", state:close())
	checkResults("dir.afterClose", pcall(iterate, state))
	for _ = 1, 600 do
		for _ in lfs.dir(path("folder")) do
			break
		end
	end
	suite.check("dir.abandoned", true)

	checkResults("rmdir.notEmpty", lfs.rmdir(path("folder")))
	checkResults("rmdir.missing", lfs.rmdir(path("missing")))
	checkResults("rmdir", lfs.rmdir(path("folder/\195\145and\195\186 \230\151\165")))
end

local function checkAttributes()
	write("file", "hello")
	local all = lfs.attributes(path("file"))
	suite.check("attributes.keys", sortedKeys(all))
	suite.check("attributes.mode", all.mode)
	suite.check("attributes.size", all.size)
	suite.check("attributes.nlink", all.nlink)
	suite.check("attributes.permissions.owner", all.permissions:sub(1, 3))
	suite.check("attributes.folder.mode", lfs.attributes(path("folder"), "mode"))
	-- One attribute asked by name is the one in the table.
	for _, name in ipairs(EVERY_NAME) do
		suite.check("attributes.byName." .. name, lfs.attributes(path("file"), name) == all[name])
	end
	-- A name that is not an attribute gives the attribute with the same first letter.
	for short, name in pairs({ mtime = "modification", atime = "access", ctime = "change", perm = "permissions" }) do
		suite.check("attributes.short." .. short, select(2, pcall(lfs.attributes, path("file"), short)) == all[name])
	end
	checkResults("attributes.unknown", pcall(lfs.attributes, path("file"), "zzz"))

	local reused = { kept = 1 }
	suite.check("attributes.intoTable", lfs.attributes(path("file"), reused) == reused and reused.size == 5 and reused.kept)
	checkResults("attributes.missing", lfs.attributes(path("missing")))
	checkResults("attributes.missing.byName", lfs.attributes(path("missing"), "mode"))
	checkResults("attributes.throughFile", lfs.attributes(path("file/x"), "mode"))
	checkResults("symlinkattributes.missing", lfs.symlinkattributes(path("missing"), "mode"))
end

local function checkTouch()
	local function times()
		return lfs.attributes(path("file"), "access"), lfs.attributes(path("file"), "modification")
	end
	checkResults("touch", lfs.touch(path("file"), 1000000001, 1000000002))
	checkResults("touch.times", times())
	lfs.touch(path("file"), 1000000003)
	checkResults("touch.oneTime", times())
	lfs.touch(path("file"), 1000000004.7, 1000000005.9)
	checkResults("touch.fractions", times())
	lfs.touch(path("file"), 4102444800, 4102444801)
	checkResults("touch.year2100", times())
	lfs.touch(path("file"))
	suite.check("touch.now", math.abs(os.time() - select(2, times())) <= 5)
	checkResults("touch.missing", lfs.touch(path("missing")))
end

local function checkLinks()
	checkResults("link", lfs.link(path("file"), path("hard")))
	suite.check("link.nlink", lfs.attributes(path("file"), "nlink"))
	checkResults("link.exists", lfs.link(path("file"), path("hard")))
	checkResults("link.symbolic", lfs.link("file", path("soft"), true))
	suite.check("soft.attributes.mode", lfs.attributes(path("soft"), "mode"))
	suite.check("soft.symlinkattributes.mode", lfs.symlinkattributes(path("soft"), "mode"))
	checkResults("soft.target", lfs.symlinkattributes(path("soft"), "target"))
	suite.check("soft.table.target", lfs.symlinkattributes(path("soft")).target)
	suite.check("file.table.target", lfs.symlinkattributes(path("file")).target)
	suite.check("file.target.falsy", not lfs.symlinkattributes(path("file"), "target"))
end

local function checkLocks()
	local file = assert(io.open(path("file"), "r+"))
	checkResults("lock", lfs.lock(file, "w"))
	checkResults("lock.range", lfs.lock(file, "r", 0, 2))
	checkResults("unlock", lfs.unlock(file))
	checkResults("lock.badMode", pcall(lfs.lock, file, "x"))
	checkResults("setmode", lfs.setmode(file, "text"))
	checkResults("setmode.binary", lfs.setmode(file, "binary"))
	file:close()
	checkResults("lock.closed", pcall(lfs.lock, file, "w"))

	local held = lfs.lock_dir(path("folder"))
	suite.check("lock_dir.type", type(held))
	suite.check("lock_dir.file", lfs.symlinkattributes(path("folder/lockfile.lfs"), "mode"))
	checkResults("lock_dir.held", lfs.lock_dir(path("folder")))
	held:free()
	suite.check("lock_dir.freed", lfs.symlinkattributes(path("folder/lockfile.lfs"), "mode") == nil)
	checkResults("lock_dir.missing", lfs.lock_dir(path("missing")))
	checkResults("lock_dir.freeWrong", pcall(held.free, {}))
end

local function checkCurrentFolder()
	local before = assert(lfs.currentdir())
	checkResults("chdir", lfs.chdir(path("folder")))
	suite.check("currentdir", lfs.currentdir():match("lfs%-case/.*$"))
	checkResults("chdir.relative", lfs.chdir(".."))
	suite.check("chdir.relative.file", lfs.attributes("file", "mode"))
	checkResults("chdir.missing", lfs.chdir(path("missing")))
	lfs.chdir(before)
	suite.check("chdir.restored", lfs.currentdir() == before)
end

suite.run(function()
	removeTree(ROOT)
	assert(lfs.mkdir(ROOT))
	checkModule()
	checkFolders()
	checkAttributes()
	checkTouch()
	checkLinks()
	checkLocks()
	checkCurrentFolder()
	removeTree(ROOT)
	suite.check("removed", lfs.attributes(ROOT, "mode") == nil)
end)
