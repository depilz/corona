-- LuaFileSystem: answers that LuaFileSystem 1.5.0 and 1.9.0 must both give, on the same system.
-- The third result of a failure and the reason at the end of the "attributes" message are new: see lfs-changed.lua.
local here = (debug.getinfo(1, "S").source:match("^@(.*[/\\])")) or ""
local case = dofile(here .. "common.lua")
local check, results = case.check, case.results

local lfs = require("lfs")
local ROOT = case.workFolder(...)
local UNICODE = "\195\145and\195\186 \230\151\165\230\156\172"

local function path(name)
	return ROOT .. "/" .. name
end

local function write(name, content)
	local file = assert(io.open(path(name), "wb"))
	file:write(content)
	file:close()
end

-- Only the first two results: 1.9.0 adds the error's number.
local function two(name, ...)
	local first, second = ...
	results(name, first, second)
end

local function names(folder)
	local list = {}
	for name in lfs.dir(folder) do
		list[#list + 1] = name
	end
	table.sort(list)
	return table.concat(list, ",")
end

local function mode(name, ask)
	return (ask or lfs.attributes)(path(name), "mode")
end

-- mkdir, rmdir
two("mkdir", lfs.mkdir(path("folder")))
two("mkdir.exists", lfs.mkdir(path("folder")))
two("mkdir.noParent", lfs.mkdir(path("missing/folder")))
two("mkdir.unicode", lfs.mkdir(path(UNICODE)))
two("mkdir.unicode.exists", lfs.mkdir(path(UNICODE)))
two("mkdir.backslash", case.windows and lfs.mkdir((path("folder/back"):gsub("/", "\\"))) or lfs.mkdir(path("folder/back")))
results("mkdir.noArgument", pcall(lfs.mkdir))
write("folder/a.txt", "a")
write(UNICODE .. "/" .. UNICODE .. ".txt", "hello")
two("rmdir.missing", lfs.rmdir(path("missing")))
two("rmdir.notEmpty", lfs.rmdir(path("folder")))

-- dir
check("dir.names", names(path("folder")))
check("dir.unicode", names(path(UNICODE)))
check("dir.root.hasUnicode", names(ROOT):find(UNICODE, 1, true) ~= nil)
check("dir.count", select("#", lfs.dir(path("folder"))))
local iterate, state = lfs.dir(path("folder"))
check("dir.state", type(state))
check("dir.next", type(state:next()))
results("dir.close", state:close())
results("dir.closedTwice", state:close())
results("dir.afterClose", pcall(iterate, state))
iterate, state = lfs.dir(path("folder"))
while iterate(state) do end
results("dir.afterEnd", pcall(iterate, state))
for _ = 1, 3000 do
	for _ in lfs.dir(path("folder")) do break end
end
check("dir.3000abandoned", true)
if case.windows then
	-- On Windows a missing folder is told by the first step, not by lfs.dir.
	local ok, step, object = pcall(lfs.dir, path("missing"))
	check("dir.missing.opens", ok)
	results("dir.missing.first", step(object))
	results("dir.missing.second", pcall(step, object))
	local longest = path("folder") .. ("/."):rep(300)
	check("dir.258", (pcall(lfs.dir, longest:sub(1, 258))))
	local long, message = pcall(lfs.dir, longest:sub(1, 259))
	results("dir.259", long, tostring(message):sub(1, 15))
end

-- attributes
write("file", "hello")
local all = lfs.attributes(path("file"))
for _, name in ipairs({ "mode", "size", "nlink", "permissions", "uid", "gid" }) do
	check("attributes." .. name, (name == "uid" or name == "gid") and not case.windows and "-" or all[name])
end
for _, name in ipairs({ "mode", "dev", "ino", "nlink", "uid", "gid", "rdev", "access", "modification", "change", "size",
	"permissions" }) do
	check("attributes.byName." .. name, lfs.attributes(path("file"), name) == all[name])
end
for _, pair in ipairs({ "m modification", "mtime modification", "atime access", "ctime change", "perm permissions", "s size",
	"d dev", "i ino", "n nlink", "u uid", "g gid", "r rdev" }) do
	local short, name = pair:match("(%S+) (%S+)")
	check("attributes.short." .. short, lfs.attributes(path("file"), short) == all[name])
end
check("attributes.unknown", (pcall(lfs.attributes, path("file"), "zzz")))
check("attributes.empty", (pcall(lfs.attributes, path("file"), "")))
local reused = { kept = 1 }
check("attributes.intoTable", lfs.attributes(path("file"), reused) == reused and reused.size == 5 and reused.kept == 1)
check("attributes.folder", mode("folder"))
check("attributes.dotdot", mode("folder/.."))
check("attributes.unicode.size", lfs.attributes(path(UNICODE .. "/" .. UNICODE .. ".txt"), "size"))
check("attributes.unicode.folder", mode(UNICODE))
check("attributes.trailingSlash.file", mode("file/"))
check("attributes.trailingSlash.folder", mode("folder/"))
local value, message = lfs.attributes(path("missing"), "mode")
results("attributes.missing", value, tostring(message):match("^cannot obtain information from file"))
check("attributes.missing.table", lfs.attributes(path("missing")))
check("attributes.noArgument", (pcall(lfs.attributes)))
check("attributes.time.now", math.abs(os.time() - all.modification) <= 5)
check("attributes.time.fraction", all.modification % 1)

-- symlinkattributes
local links = lfs.symlinkattributes(path("file"))
check("symlinkattributes.table", type(links))
check("symlinkattributes.size", links.size)
check("symlinkattributes.folder.table", type(lfs.symlinkattributes(path("folder"))))
check("symlinkattributes.folder.mode", mode("folder", lfs.symlinkattributes))
check("symlinkattributes.missing", mode("missing", lfs.symlinkattributes))
check("symlinkattributes.unicode", mode(UNICODE, lfs.symlinkattributes))
check("symlinkattributes.file.target", links.target)
if case.windows then
	results("symlinkattributes.target", lfs.symlinkattributes(path("file"), "target"))
end

-- touch
local function times()
	return lfs.attributes(path("file"), "access"), lfs.attributes(path("file"), "modification")
end
two("touch", lfs.touch(path("file"), 1000000001, 1000000002))
results("touch.times", times())
lfs.touch(path("file"), 1000000003)
results("touch.oneTime", times())
lfs.touch(path("file"), 1000000004.7, 1000000005.9)
results("touch.fractions", times())
lfs.touch(path("file"), 2147483647, 2147483648)
results("touch.2038", times())
lfs.touch(path("file"), 4102444800, 4102444801)
results("touch.2100", times())
lfs.touch(path("file"), "1000000006", "1000000007")
results("touch.text", times())
two("touch.now", lfs.touch(path("file")))
check("touch.now.near", math.abs(os.time() - select(2, times())) <= 5)
two("touch.missing", lfs.touch(path("missing")))
check("touch.badTime", (pcall(lfs.touch, path("file"), "x")))

-- chdir, currentdir
local before = lfs.currentdir()
check("currentdir.type", type(before))
two("chdir", lfs.chdir(path(UNICODE)))
check("currentdir.unicode", lfs.currentdir():sub(-#UNICODE) == UNICODE)
check("currentdir.separator", lfs.currentdir():match("[/\\]") == package.config:sub(1, 1))
check("chdir.relative.file", lfs.attributes(UNICODE .. ".txt", "size"))
two("chdir.up", lfs.chdir(".."))
check("chdir.up.file", lfs.attributes("file", "mode"))
local gone, why = lfs.chdir(path("missing"))
results("chdir.missing", gone, tostring(why):match("^Unable to change working directory to '"))
lfs.chdir(before)
check("chdir.back", lfs.currentdir() == before)
-- A folder whose path is long but still allowed everywhere.
local deep, step = path("deep"), ("d"):rep(40)
lfs.mkdir(deep)
while #deep + 41 < 236 do
	deep = deep .. "/" .. step
	lfs.mkdir(deep)
end
check("currentdir.long.chdir", (lfs.chdir(deep)))
check("currentdir.long", #lfs.currentdir() >= #deep and lfs.currentdir():sub(-40) == step)
lfs.chdir(before)

-- lock, unlock, setmode
local file = assert(io.open(path("file"), "r+b"))
two("lock", lfs.lock(file, "w"))
two("unlock", lfs.unlock(file))
two("lock.range", lfs.lock(file, "w", 1, 2))
two("unlock.range", lfs.unlock(file, 1, 2))
results("lock.badMode", (pcall(lfs.lock, file, "x")))
if case.windows then
	-- Lua opens with _wfopen_s here, which shares a file only between readers: one open for writing cannot be opened again.
	local second, refusal = io.open(path("file"), "r+b")
	results("open.second", second, tostring(refusal):match("[^:]*$"))
	if second then second:close() end
	-- So the lock is held by one reader and asked for by another. Windows locks belong to the handle, not to the program.
	file:close()
	file = assert(io.open(path("file"), "rb"))
	local other = assert(io.open(path("file"), "rb"))
	two("lock.reader", lfs.lock(file, "w", 0, 1))
	two("lock.held", lfs.lock(other, "w", 0, 1))
	two("unlock.reader", lfs.unlock(file, 0, 1))
	two("lock.freed", lfs.lock(other, "w", 0, 1))
	lfs.unlock(other, 0, 1)
	other:close()
	file:close()
	file = assert(io.open(path("file"), "r+b"))
	two("unlock.notLocked", lfs.unlock(file, 0, 1))
	results("setmode.text", lfs.setmode(file, "text"))
	results("setmode.binary", lfs.setmode(file, "binary"))
end
check("setmode.badMode", (pcall(lfs.setmode, file, "x")))
file:close()
results("lock.closed", (pcall(lfs.lock, file, "w")))
results("setmode.closed", (pcall(lfs.setmode, file, "text")))
check("lock.noFile", (pcall(lfs.lock, "x", "w")))

-- lock_dir
local lockName = path("folder/lockfile.lfs")
local held = lfs.lock_dir(path("folder"))
check("lock_dir", type(held))
check("lock_dir.file", lfs.symlinkattributes(lockName, "mode") ~= nil)
two("lock_dir.held", lfs.lock_dir(path("folder")))
results("lock_dir.free", held:free())
check("lock_dir.free.file", lfs.symlinkattributes(lockName, "mode"))
two("lock_dir.missing", lfs.lock_dir(path("missing")))
local again = lfs.lock_dir(path(UNICODE))
check("lock_dir.unicode", type(again))
again = nil
collectgarbage()
check("lock_dir.collected", lfs.symlinkattributes(path(UNICODE .. "/lockfile.lfs"), "mode"))
-- A lock file that something else left behind is not taken over.
write("folder/lockfile.lfs", "left")
two("lock_dir.leftFile", lfs.lock_dir(path("folder")))
check("lock_dir.leftFile.kept", lfs.attributes(lockName, "size"))
os.remove(lockName)

local fields = {}
for key in pairs(lfs) do fields[#fields + 1] = key end
table.sort(fields)
check("fields", table.concat(fields, ","))
check("global", rawget(_G, "lfs") == lfs)
case.done()
