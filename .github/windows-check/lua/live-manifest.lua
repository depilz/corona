-- The two text files of a Live Build, written for a small project by the Android packager's own Lua file: the list of
-- the project's files and the exclude list. Both are compared whole. The project's path ends in the system's separator.
local suite = require("harness")
local lfs = require("lfs")

local REPOSITORY = (debug.getinfo(1, "S").source:match("^@(.*[/\\])") or "") .. "../../../"
local SEPARATOR = package.config:sub(1, 1)
local WORK = system.pathForFile("", system.TemporaryDirectory)
-- In this order, which is not the list's, and each with a time of its own.
local FILES = {
	"main.lua",
	"Zeta.txt",
	"alpha.txt",
	"caf\195\169 1.txt", -- in the Western code page
	"\206\177\206\178/\230\151\165.txt", -- outside it
	"sub/deep/in.txt",
	"sub/secret.dat", -- left out by the project: a file, and a folder at two depths
	"skip/a.txt",
	"sub/skip/deep/b.txt",
	"notes.log", -- left out by the packager
	".hidden",
	"AndroidResources/res.xml",
	"CVS/entry", -- left out by the list itself
}
local FIRST_TIME = 1700000000

local function read(path)
	local file = assert(io.open(path, "rb"))
	local text = file:read("*a")
	file:close()
	return text
end

local function write(path, text)
	local file = assert(io.open(path, "wb"))
	file:write(text)
	file:close()
end

local function makeProject(project)
	assert(lfs.mkdir(project))
	for index, name in ipairs(FILES) do
		for folder in name:gmatch("()/") do
			lfs.mkdir(project .. "/" .. name:sub(1, folder - 1))
		end
		write(project .. "/" .. name, "x")
		assert(lfs.touch(project .. "/" .. name, FIRST_TIME + index, FIRST_TIME + index))
	end
	write(project .. "/build.settings", 'settings = { excludeFiles = { all = { "secret.dat", "skip" } } }\n')
	assert(lfs.touch(project .. "/build.settings", FIRST_TIME, FIRST_TIME))
end

-- What body() returns, and what it prints.
local function silently(body)
	local realPrint, printed = print, {}
	print = function(...)
		printed[#printed + 1] = table.concat({ ... }, "\t")
	end
	local ok, result = pcall(body)
	print = realPrint
	assert(ok, result)
	return result, table.concat(printed, "\n")
end

suite.run(function()
	package.path = REPOSITORY .. "platform/resources/?.lua;" .. package.path
	arg = nil -- with "arg" set, the packager's file runs its command line and exits
	dofile(REPOSITORY .. "platform/android/create_build_properties.lua")

	local output, project = WORK .. "/output-folder", WORK .. "/project"
	assert(lfs.mkdir(output))
	makeProject(project)
	project = project .. SEPARATOR

	local failure, printed = silently(function()
		return androidCreateProperties(output, "com.example.test", project, 1, "1.0", "none", "Test")
	end)
	suite.check("properties.failure", failure)
	suite.check("properties.printed", printed)
	failure, printed = silently(function()
		return androidWriteLiveBuildManifest(output, project)
	end)
	suite.check("list.failure", failure)
	suite.check("list.printed", printed)
	suite.check("list", read(output .. "/output/assets/_corona_live_build_manifest.txt"))
	suite.check("excludes", read(output .. "/output/assets/_corona_live_build_exclude.txt"))
end)
