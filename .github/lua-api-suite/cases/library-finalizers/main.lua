-- The finalizers of the sockets and of the lfs folder lock, run by a garbage collection. An object of the right type
-- is closed. An object whose metatable is no longer the library's is left alone: its finalizer neither raises nor
-- ends the app, also when the engine collects outside any protected call.
local suite = require("harness")
local lfs = require("lfs")
local socket = require("socket")

local FOLDER = system.pathForFile("", system.TemporaryDirectory):gsub("/+$", "") .. "/library-finalizers-case"
-- A folder of its own for each lock: on Windows a lock's file cannot be removed while the lock is open.
local lockFolders = {}
local lockFile

local create = {
	tcp = function()
		return assert(socket.tcp())
	end,
	udp = function()
		return assert(socket.udp())
	end,
	lock = function()
		local folder = FOLDER .. "/" .. #lockFolders + 1
		lockFolders[#lockFolders + 1] = folder
		lockFile = folder .. "/lockfile.lfs"
		lfs.mkdir(folder)
		os.remove(lockFile)
		return assert(lfs.lock_dir(folder))
	end,
}
local KINDS = { "tcp", "udp", "lock" }

-- Swaps the object's metatable for another one that keeps only the finalizer. The library's own metatable, shared by
-- every object of the kind, is not touched.
local function damage(object)
	debug.setmetatable(object, { __gc = getmetatable(object).__gc })
end

-- Makes an object, damages it and lets go of it. Returns a table with the object as its only key, a weak one: the table
-- is empty once one collection has run the finalizer and the next has freed the object.
local function dropDamaged(kind)
	local seen = setmetatable({}, { __mode = "k" })
	local object = create[kind]()
	damage(object)
	seen[object] = true
	return seen
end

local function checkHealthy()
	local server = assert(socket.bind("127.0.0.1", 0))
	local _, port = server:getsockname()
	local client = assert(socket.connect("127.0.0.1", port))
	local peer = assert(server:accept())
	peer:settimeout(5)
	client = nil
	collectgarbage()
	suite.check("healthy.tcp.peerSees", select(2, peer:receive()))
	peer:close()
	server:close()

	create.lock()
	suite.check("healthy.lock.file", lfs.symlinkattributes(lockFile, "mode"))
	collectgarbage()
	suite.check("healthy.lock.fileAfter", lfs.symlinkattributes(lockFile, "mode") == nil)

	-- More sockets than a process may have open by default (256): the finalizer closes them.
	for i = 1, 600 do
		assert(create.tcp():bind("127.0.0.1", 0))
		if i % 50 == 0 then
			collectgarbage()
		end
	end
	suite.check("healthy.tcp.600Dropped", true)
end

local function checkProtected(kind)
	local seen = dropDamaged(kind)
	local ok, message = pcall(collectgarbage)
	suite.check("damaged." .. kind .. ".collect", ok)
	suite.check("damaged." .. kind .. ".message", not ok and message or nil)
	collectgarbage()
	suite.check("damaged." .. kind .. ".gone", next(seen) == nil)
	-- The next object of the kind works.
	local object = create[kind]()
	suite.check("damaged." .. kind .. ".next", tostring(object):match("^%a+"))
	if kind == "lock" then
		object:free()
	else
		suite.check("damaged." .. kind .. ".next.close", object:close())
	end
end

-- The engine runs a full collection after a listener's error, outside any protected call. The error is a table, so
-- that the harness does not end the case for it.
local function checkEngineCollect(kind)
	local seen
	timer.performWithDelay(1, function()
		collectgarbage("stop")
		seen = dropDamaged(kind)
		error({})
	end)
	suite.wait(function(resume)
		timer.performWithDelay(100, resume)
	end)
	collectgarbage("restart")
	collectgarbage()
	suite.check("engineCollect." .. kind .. ".gone", next(seen) == nil)
end

suite.run(function()
	lfs.mkdir(FOLDER)
	checkHealthy()
	for _, kind in ipairs(KINDS) do
		checkProtected(kind)
	end
	-- Before the repair, the first of these ends the app.
	for _, kind in ipairs(KINDS) do
		checkEngineCollect(kind)
	end
	for _, folder in ipairs(lockFolders) do
		os.remove(folder .. "/lockfile.lfs")
		lfs.rmdir(folder)
	end
	-- On Windows a lock that is still open keeps its folder.
	suite.check("folder.removed", lfs.rmdir(FOLDER))
end)
