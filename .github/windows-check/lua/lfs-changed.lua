-- LuaFileSystem: the answers that change from 1.5.0 to 1.9.0. lfs-changed.<system>-<old|new>.txt hold what to expect.
local here = (debug.getinfo(1, "S").source:match("^@(.*[/\\])")) or ""
local case = dofile(here .. "common.lua")
local check, results = case.check, case.results

local lfs = require("lfs")
local ROOT = case.workFolder(...)
local UNICODE = "\195\145and\195\186"

local function path(name)
	return ROOT .. "/" .. name
end

local function write(name, content)
	local file = assert(io.open(path(name), "wb"))
	file:write(content)
	file:close()
end

lfs.mkdir(path("folder"))
write("file", "hello")
write(UNICODE, "hello")

check("version", lfs._VERSION)
check("copyright", lfs._COPYRIGHT)
for _, name in ipairs({ "blocks", "blksize" }) do
	local ok, value = pcall(lfs.attributes, path("file"), name)
	check(name .. ".returned", ok)
	check(name .. ".isTheTableField", ok and value == lfs.attributes(path("file"))[name])
	if not ok then
		check(name .. ".message", value)
	end
end
results("unknown", pcall(lfs.attributes, path("file"), "zzz"))
results("attributes.missing", lfs.attributes(path("missing"), "mode"))
results("mkdir.exists", lfs.mkdir(path("folder")))
results("rmdir.missing", lfs.rmdir(path("missing")))
results("touch.missing", lfs.touch(path("missing")))
-- On Windows 1.5.0 reads this path in the system's code page and does not find the file.
results("touch.unicode", lfs.touch(path(UNICODE), 1000000001, 1000000002))
check("touch.unicode.time", lfs.attributes(path(UNICODE), "modification") == 1000000002)

results("link", (lfs.link(path("file"), path("hard"))))
check("link.size", lfs.attributes(path("hard"), "size"))
check("link.nlink", lfs.attributes(path("file"), "nlink"))
check("link.missing", (lfs.link(path("missing"), path("hard2"))))
check("link.exists", (lfs.link(path("file"), path("hard"))))
check("link.unicode", (lfs.link(path(UNICODE), path(UNICODE .. "-link"))))
check("link.unicode.mode", lfs.attributes(path(UNICODE .. "-link"), "mode"))
if case.windows then
	results("link.hard.folder", lfs.link(path("folder"), path("hardFolder")))
end
-- A symbolic link needs a right on Windows (an administrator, or developer mode): the line says which it was.
local made = lfs.link("file", path("soft"), true)
check("link.symbolic", made)
if made then
	check("link.symbolic.attributes", lfs.attributes(path("soft"), "mode"))
	check("link.symbolic.symlinkattributes", lfs.symlinkattributes(path("soft"), "mode"))
	check("link.symbolic.target", (lfs.symlinkattributes(path("soft"), "target")))
end

-- Frees a lock twice, with other handles opened in between: 1.5.0 closes the handle a second time on Windows.
local held = lfs.lock_dir(path("folder"))
held:free()
check("lock_dir.free.twice", (pcall(held.free, held)))
case.done()
