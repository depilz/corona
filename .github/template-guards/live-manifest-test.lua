-- Checks the two text files the Android packager puts in a Live Build on macOS:
-- the manifest (one line per project file) and the copy of the exclude list.
--
-- Run from anywhere, on a Mac, with the Lua of the repository:
--   bin/mac/lua .github/template-guards/live-manifest-test.lua
--
-- It loads the real platform/android/create_build_properties.lua, builds small
-- projects in a temporary folder with fixed file times, and compares the whole
-- manifest. The expected lines are what Apache Ant 1.8.1, which writes these
-- files on the other platforms, gives for the same projects. A case with
-- "differs" says where the two are meant to differ.

local scriptDir = arg[0]:match("^(.*)/") or "."
local root = scriptDir .. "/../.."
package.cpath = root .. "/bin/mac/?.so;" .. package.cpath
package.path = root .. "/platform/resources/?.lua;" .. package.path

local lfs = require("lfs")

arg = nil -- with "arg" set, the packager's file runs its command line and exits
dofile(root .. "/platform/android/create_build_properties.lua")

local realPrint = print
local printed = {}
print = function(...)
	printed[#printed + 1] = table.concat({...}, "\t")
end

local tmpRoot = os.tmpname()
os.remove(tmpRoot)
assert(lfs.mkdir(tmpRoot))

local T = 1700000000 -- the time of every file that sets no other
local MANIFEST = "/output/assets/_corona_live_build_manifest.txt"
local EXCLUDE = "/output/assets/_corona_live_build_exclude.txt"

local function readFile(path)
	local file = io.open(path, "rb")
	local text = file and file:read("*a")
	if file then
		file:close()
	end
	return text
end

local function writeFile(path, text)
	local file = assert(io.open(path, "wb"))
	assert(file:write(text))
	file:close()
end

local function quote(text)
	return "'" .. text:gsub("'", "'\\''") .. "'"
end

-- Runs a command on one path, for what lfs cannot do.
local function run(command, path)
	assert(os.execute(command .. " " .. quote(path)) == 0, command)
end

-- Adds a file and its folders to a project. "time" is in seconds, or a UTC
-- date with a fraction for touch -d.
local function addFile(project, path, time)
	for folder in path:gmatch("()/") do
		lfs.mkdir(project .. "/" .. path:sub(1, folder - 1))
	end
	local full = project .. "/" .. path
	writeFile(full, "x")
	if type(time) == "string" then
		run("/usr/bin/touch -d " .. time, full)
	else
		assert(lfs.touch(full, time or T, time or T))
	end
end

local function addFiles(project, paths)
	for _, path in ipairs(paths) do
		addFile(project, path)
	end
end

local function addLink(project, target, path)
	assert(lfs.link(target, project .. "/" .. path, true))
end

-- The lines for files that all have the time T.
local function lines(paths)
	local result = {}
	for _, path in ipairs(paths) do
		result[#result + 1] = "0 / " .. T .. " / " .. path .. " //\n"
	end
	return table.concat(result)
end

-- Fields of a case:
--   build(project, tmpDir)  fills the empty project
--   user                    excludeFiles.all of build.settings; the packager writes the exclude list
--   excludes                the text of the exclude list, instead of "user"
--   want                    the whole manifest
--   warning                 what the one printed line must contain; without it nothing is printed
--   failure                 what the returned error must contain; without it the call succeeds
--   suffix                  added to the project path
--   differs                 where Ant's result is another one
local cases = {
	{
		name = "names, letter case and order",
		build = function(project)
			addFiles(project, { "main.lua", "config.lua", "Zeta.txt", "alpha.txt", "B/z.txt", "a-b", "a.b", "a/b",
				"with space.txt", "a / b.txt", "\195\177and\195\186 caf\195\169.txt", "caf\101\204\129.txt",
				"q'$HOME`id`\".txt", "comma,semi;colon:.txt" })
		end,
		user = {},
		want = lines {
			"/B/z.txt", "/Zeta.txt", "/a / b.txt", "/a-b", "/a.b", "/a/b", "/alpha.txt", "/build.settings",
			"/cafe\204\129.txt", "/comma,semi;colon:.txt", "/config.lua", "/main.lua", "/q'$HOME`id`\".txt",
			"/with space.txt", "/\195\177and\195\186 caf\195\169.txt",
		},
	},
	{
		name = "times are rounded down to the second",
		build = function(project)
			addFile(project, "a", "2023-11-14T22:13:20.999999999Z")
			addFile(project, "b", "2023-11-14T22:13:20.5Z")
			addFile(project, "c", 1700000001)
			addFile(project, "d", 0)
			addFile(project, "e", 4102444800)
		end,
		user = {},
		want =
			"0 / 1700000000 / /a //\n" ..
			"0 / 1700000000 / /b //\n" ..
			"0 / 1700000000 / /build.settings //\n" ..
			"0 / 1700000001 / /c //\n" ..
			"0 / 0 / /d //\n" ..
			"0 / 4102444800 / /e //\n",
	},
	{
		name = "a time before 1970",
		differs = "Ant rounds towards 1970 (-1); the server and this list round down",
		build = function(project)
			addFile(project, "old", "1969-12-31T23:59:58.5Z")
		end,
		user = {},
		want =
			"0 / 1700000000 / /build.settings //\n" ..
			"0 / -2 / /old //\n",
	},
	{
		name = "links to a file, to a folder and to nowhere",
		build = function(project)
			addFile(project, "real.txt", 1600000000)
			addFile(project, "folder/in.txt", 1600000001)
			addLink(project, "real.txt", "link.txt")
			addLink(project, "folder", "linked")
			addLink(project, "nowhere", "dangling")
			addLink(project, "itself", "itself")
		end,
		user = {},
		want =
			"0 / 1700000000 / /build.settings //\n" ..
			"0 / 0 / /dangling //\n" ..
			"0 / 1600000001 / /folder/in.txt //\n" ..
			"0 / 0 / /itself //\n" ..
			"0 / 1600000000 / /link.txt //\n" ..
			"0 / 1600000001 / /linked/in.txt //\n" ..
			"0 / 1600000000 / /real.txt //\n",
	},
	{
		name = "a link to its parent folder",
		differs = "Ant goes round five more times",
		build = function(project)
			addFiles(project, { "main.lua", "sub/in.txt" })
			addLink(project, "..", "sub/loop")
		end,
		user = {},
		want = lines {
			"/build.settings", "/main.lua", "/sub/in.txt", "/sub/loop/build.settings", "/sub/loop/main.lua",
			"/sub/loop/sub/in.txt",
		},
	},
	{
		name = "two folders linked to each other",
		differs = "Ant goes round several more times",
		build = function(project)
			addFiles(project, { "x/1", "y/2" })
			addLink(project, "../y", "x/y")
			addLink(project, "../x", "y/x")
		end,
		user = {},
		want = lines { "/build.settings", "/x/1", "/x/y/2", "/x/y/x/1", "/y/2", "/y/x/1", "/y/x/y/2" },
	},
	{
		name = "an empty folder",
		build = function(project)
			addFile(project, "main.lua")
			assert(lfs.mkdir(project .. "/empty"))
		end,
		user = {},
		want = lines { "/build.settings", "/main.lua" },
	},
	{
		name = "an empty project",
		build = function() end,
		excludes = "**/*.log\n",
		want = "",
	},
	{
		name = "Ant's default excludes, and names close to them",
		build = function(project)
			addFiles(project, { "a~", "sub/b~", "#c#", ".#d", "%e%", "._f", "1/CVS", "CVS/g", "2/CVS/deep/h", ".cvsignore",
				"3/SCCS", "SCCS/i", "vssver.scc", "4/.svn", ".svn/j", "sub/.DS_Store", "deep/er/vssver.scc" })
			addFiles(project, { "~a", "#c", "d#", "%e", "f%", "CVSx", "xCVS/k", "5/cvs", "sccs.txt", "vssver.scc.txt",
				".svnx", ".gitignore", ".git/config", ".hg/l", ".DS_Store2" })
		end,
		excludes = "**/none\n",
		want = lines {
			"/#c", "/%e", "/.DS_Store2", "/.git/config", "/.gitignore", "/.hg/l", "/.svnx", "/5/cvs", "/CVSx",
			"/d#", "/f%", "/sccs.txt", "/vssver.scc.txt", "/xCVS/k", "/~a",
		},
	},
	{
		name = "the packager's own excludes: dot files, build.properties, AndroidResources",
		build = function(project)
			addFiles(project, { ".hidden", ".git/config", "sub/.x/y", "a.log", "b.lu", "c.apk", "d.config", "build.properties",
				"AndroidResources/res/e.xml", "sub/AndroidResources/f", "main.lua", "config.lua", "LOUD.LOG", "log" })
		end,
		user = {},
		want = lines { "/LOUD.LOG", "/build.settings", "/config.lua", "/log", "/main.lua" },
	},
	{
		name = "user excludes: a file, a folder, ? and *",
		build = function(project)
			addFiles(project, { "secret.dat", "sub/secret.dat", "x/Secret.dat", "secretXdat", "skip/a", "skip/deep/b",
				"sub/skip/c", "skipped/d", "img1.png", "img12.png", "img\195\177.png", "img.png", "docs/a.md", "docs/deep/b.md",
				"sub/docs/c.md", "a+b(1)[2]%-^$.txt", "aab1.txt", "bin/raw", "bin/sub/raw", "art/one/two/raw.psd",
				"art/raw.psd", "art/raw.psd.txt", "named/inner/z", "tail/k", "back/slash", "other/skip" })
		end,
		user = { "secret.dat", "skip", "img?.png", "docs/*.md", "a+b(1)[2]%-^$.txt", "inner", "art/**/raw.psd", "tail/",
			"back\\slash", "b?n/r*w" },
		want = lines {
			"/aab1.txt", "/art/raw.psd.txt", "/bin/sub/raw", "/build.settings", "/docs/deep/b.md", "/img.png",
			"/img12.png", "/named/inner/z", "/secretXdat", "/skipped/d", "/x/Secret.dat",
		},
	},
	{
		name = "Icon with a carriage return",
		build = function(project)
			addFiles(project, { "Icon\r", "sub/Icon\r", "Icon", "Icon\rs" })
		end,
		excludes = "**/none\n",
		want = lines { "/Icon", "/Icon\rs" },
	},
	{
		name = "a project path that ends in /",
		differs = "with Ant every path lost its first /",
		suffix = "/",
		build = function(project)
			addFiles(project, { "main.lua", "sub/in.txt" })
		end,
		user = {},
		want = lines { "/build.settings", "/main.lua", "/sub/in.txt" },
	},
	{
		name = "the exclude list is copied byte for byte, and its odd lines are read",
		build = function(project)
			addFiles(project, { "a.one", "b.two", "c.three", "d.four", "e.four ", "five/x" })
		end,
		excludes = "\n**/*.one\r\n\r\n**/*.two\n\n\n**/*.none\195\177\n**/five/\n**/*.four ",
		want = lines { "/c.three", "/d.four" },
	},
	{
		name = "a name with a line break",
		build = function(project)
			addFiles(project, { "a.txt", "b\nc.txt", "d.txt" })
		end,
		user = {},
		want = lines { "/a.txt", "/b\nc.txt", "/build.settings", "/d.txt" },
	},
	{
		name = "a name with a backslash",
		differs = "Ant writes /a/b.txt with time 0, a file that does not exist",
		build = function(project)
			addFiles(project, { "a\\b.txt" })
		end,
		user = {},
		want = lines { "/a\\b.txt", "/build.settings" },
	},
	{
		name = "an unreadable file, and a folder whose files cannot be looked at",
		build = function(project)
			addFiles(project, { "locked.txt", "closed/a.txt" })
			run("/bin/chmod 000", project .. "/locked.txt")
			run("/bin/chmod 644", project .. "/closed")
		end,
		user = {},
		want =
			"0 / 1700000000 / /build.settings //\n" ..
			"0 / 0 / /closed/a.txt //\n" ..
			"0 / 1700000000 / /locked.txt //\n",
	},
	{
		name = "an unreadable folder",
		differs = "Ant lists the folder as if it were a file",
		build = function(project)
			addFiles(project, { "locked/a.txt", "left-out/b.txt", "main.lua" })
			run("/bin/chmod 000", project .. "/locked")
			-- An excluded folder is never opened, so it prints nothing.
			run("/bin/chmod 000", project .. "/left-out")
		end,
		user = { "left-out" },
		want = lines { "/build.settings", "/main.lua" },
		warning = "/project/locked",
	},
	{
		name = "no project folder",
		differs = "Ant writes the same empty file and prints nothing",
		build = function(project)
			assert(lfs.rmdir(project))
		end,
		excludes = "",
		want = "",
		warning = "/project",
	},
	{
		name = "a manifest that cannot be written does not stop the build",
		differs = "Ant prints nothing",
		build = function(project, tmpDir)
			addFile(project, "main.lua")
			assert(lfs.mkdir(tmpDir .. "/output"))
			assert(lfs.mkdir(tmpDir .. "/output/assets"))
			assert(lfs.mkdir(tmpDir .. MANIFEST))
		end,
		user = {},
		warning = "_corona_live_build_manifest.txt",
	},
	{
		name = "an exclude list that cannot be copied stops the build",
		build = function(project, tmpDir)
			addFile(project, "main.lua")
			writeFile(tmpDir .. "/output", "x")
		end,
		user = {},
		failure = "_corona_live_build_exclude.txt",
	},
	{
		name = "no exclude list stops the build",
		build = function(project)
			addFile(project, "main.lua")
		end,
		failure = "excludesfile.properties",
	},
}

-- Writes the exclude list of a case into tmpDir.
local function prepareExcludes(case, project, tmpDir)
	if case.excludes then
		writeFile(tmpDir .. "/excludesfile.properties", case.excludes)
	elseif case.user then
		local quoted = {}
		for index, pattern in ipairs(case.user) do
			quoted[index] = string.format("%q", pattern)
		end
		addFile(project, "build.settings")
		writeFile(project .. "/build.settings",
			"settings = { excludeFiles = { all = { " .. table.concat(quoted, ", ") .. " } } }\n")
		assert(lfs.touch(project .. "/build.settings", T, T))
		assert(androidCreateProperties(tmpDir, "com.example.test", project, 1, "1.0", "none", "Test") == nil)
	end
end

-- Returns nil when the case passes, or what is wrong.
local function check(case, folder)
	local tmpDir, project = folder .. "/tmp", folder .. "/project"
	assert(lfs.mkdir(folder) and lfs.mkdir(tmpDir) and lfs.mkdir(project))
	case.build(project, tmpDir)
	prepareExcludes(case, project, tmpDir)

	printed = {}
	local failure = androidWriteLiveBuildManifest(tmpDir, project .. (case.suffix or ""))

	if case.failure then
		if not (type(failure) == "string" and failure:find(case.failure, 1, true)) then
			return "wanted an error that names " .. case.failure .. ", got " .. tostring(failure)
		end
		return nil
	end
	if failure ~= nil then
		return "unexpected error: " .. tostring(failure)
	end
	if #printed ~= (case.warning and 1 or 0) or (case.warning and not printed[1]:find(case.warning, 1, true)) then
		return "unexpected output: " .. table.concat(printed, "\n")
	end
	if readFile(tmpDir .. EXCLUDE) ~= readFile(tmpDir .. "/excludesfile.properties") then
		return "the exclude list is not the same"
	end
	local manifest = readFile(tmpDir .. MANIFEST)
	if case.want and manifest ~= case.want then
		return "wanted:\n" .. case.want .. "got:\n" .. tostring(manifest)
	end
	return nil
end

local globals = {}
for name in pairs(_G) do
	globals[name] = true
end

local failures = 0
local function report(name, problem)
	if problem then
		failures = failures + 1
	end
	realPrint((problem and "FAIL: " or "PASS: ") .. name .. (problem and "\n" .. problem or ""))
end

for index, case in ipairs(cases) do
	local ok, problem = pcall(check, case, tmpRoot .. "/" .. index)
	report(case.name, problem or (not ok and "error") or nil)
end

-- "settings" and "attrs" are globals of androidCreateProperties().
globals.settings, globals.attrs = true, true
local leaked = {}
for name in pairs(_G) do
	if not globals[name] then
		leaked[#leaked + 1] = tostring(name)
	end
end
report("no new global variable", leaked[1] and table.concat(leaked, ", ") or nil)

os.execute("/bin/chmod -R u+rwX " .. quote(tmpRoot))
os.execute("/bin/rm -rf " .. quote(tmpRoot))
realPrint(string.format("%d of %d cases passed", #cases + 1 - failures, #cases + 1))
os.exit(failures == 0 and 0 or 1)
