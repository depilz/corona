-- Plugin lock cases for the plugin collector, run by run.sh on the engine's own Lua 5.1.
-- Usage: lua cases.lua <path of CoronaBuilderPluginCollector.lua> <scratch folder>
--
-- The engine's native pluginCollector_sha256 is not tested here: this file stands in for it with
-- sha256sum (or shasum -a 256). The network is stood in for by fetch and download functions.

local collectorPath, work = arg[1], arg[2]
local json = require "json"

local function q(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
local function sh(cmd) assert(os.execute(cmd) == 0, cmd) end
local function exists(path) local f = io.open(path, "rb") if f then f:close() end return f ~= nil end

local function write(path, text)
    sh("mkdir -p " .. q(path:match("^(.*)/")))
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
end

-- What SOLAR2D_PLUGIN_LOCK holds for the running case; nil is unset.
local lockVariable
local realGetenv = os.getenv
os.getenv = function(name)
    if name == "SOLAR2D_PLUGIN_LOCK" then return lockVariable end
    return realGetenv(name)
end

local hashCommand = os.execute("command -v sha256sum > /dev/null 2>&1") == 0 and "sha256sum" or "shasum -a 256"
local function sha256(path)
    if not exists(path) then return nil, "cannot open '" .. path .. "'" end
    local p = io.popen(hashCommand .. " < " .. q(path))
    local out = p:read("*all")
    p:close()
    return out:match("^(%x+)")
end

local hashCalls = 0
local function standInHash(path)
    hashCalls = hashCalls + 1
    return sha256(path)
end

local sources = 0
-- A plugin archive whose metadata.lua lists deps ({ [plugin] = publisherId }); returns its sha256.
local function makeArchive(path, payload, deps)
    sources = sources + 1
    local src = work .. "/src" .. sources
    local list = {}
    for plugin, publisher in pairs(deps or {}) do
        list[#list + 1] = string.format("[%q] = %q", plugin, publisher)
    end
    write(src .. "/metadata.lua", "return { coronaManifest = { dependencies = { " .. table.concat(list, ", ") .. " } } }\n")
    write(src .. "/payload.txt", payload)
    sh("mkdir -p " .. q(path:match("^(.*)/")))
    sh("tar -czf " .. q(path) .. " -C " .. q(src) .. " metadata.lua payload.txt")
    return sha256(path)
end

local function offline() return nil, "offline" end

local cases = 0
local function newCase(name)
    cases = cases + 1
    local dir = work .. "/case" .. cases
    sh("mkdir -p " .. q(dir .. "/storage") .. " " .. q(dir .. "/dst"))
    return { name = name, dir = dir, storage = dir .. "/storage", dst = dir .. "/dst", lock = dir .. "/lock.json" }
end

local function writeLock(case, strict, plugins)
    write(case.lock, json.encode({ format = 1, strict = strict, plugins = plugins }))
    lockVariable = case.lock
end

local function sample(publisher, plugin) return { [plugin] = { publisherId = publisher } } end

local function collect(case, plugins, extra)
    local params = {
        pluginPlatform = "iphone", build = "3736", destinationDirectory = case.dst, pluginStorage = case.storage,
        plugins = plugins, fetch = offline, download = offline,
    }
    for k, v in pairs(extra or {}) do params[k] = v end
    hashCalls = 0
    pluginCollector_sha256 = standInHash
    return dofile(collectorPath).collect(params)
end

local failures = 0
local current
local function check(ok, what)
    if not ok then
        failures = failures + 1
        print("FAIL " .. current .. ": " .. what)
    end
    return ok
end

local function refused(result, ...)
    if not check(type(result) == "string", "expected a refusal, got " .. tostring(result)) then return end
    check(result:sub(1, 20) == "error: plugin lock: ", "refusal does not start with 'error: plugin lock: ': " .. result)
    check(not result:find("\n"), "refusal is not one line: " .. result)
    for _, text in ipairs({ ... }) do
        check(result:find(text, 1, true), "refusal does not name '" .. text .. "': " .. result)
    end
end

local function passed(result)
    check(result == nil, "expected no error, got " .. tostring(result))
end

local P, A = "com.example", "plugin.sample"
local function storageArchive(case, platform, payload, deps)
    return makeArchive(case.storage .. "/" .. P .. "/" .. A .. "/" .. platform .. "/data.tgz", payload, deps)
end

local tests = {}
local function test(name, run) tests[#tests + 1] = { name = name, run = run } end

test("variable unset: no hashing, deleting or output", function(case)
    storageArchive(case, "iphone", "good")
    write(case.lock, "not a lock")
    lockVariable = nil
    makeArchive(case.dst .. "/plugin.stale/data.tgz", "stale")
    write(case.storage .. "/" .. P .. "/plugin.stale/IgnoreMissing", "")
    local plugins = sample(P, A)
    plugins["plugin.stale"] = { publisherId = P }
    passed(collect(case, plugins))
    check(hashCalls == 0, "hashed " .. hashCalls .. " files")
    check(exists(case.dst .. "/" .. A .. "/data.tgz"), "archive not gathered")
    check(exists(case.dst .. "/plugin.stale/data.tgz"), "stale archive deleted")
end)

test("match", function(case)
    local good = storageArchive(case, "iphone", "good")
    writeLock(case, true, { [P .. "/" .. A] = { sha256 = { iphone = good } } })
    passed(collect(case, sample(P, A)))
    check(hashCalls == 1, "hashed " .. hashCalls .. " files")
    check(sha256(case.dst .. "/" .. A .. "/data.tgz") == good, "gathered archive is not the locked one")
end)

test("mismatch: no second source, no fallback platform", function(case)
    local base = case.storage .. "/" .. P .. "/" .. A
    local bad = makeArchive(base .. "/2020.3000/iphone/data.tgz", "bad")
    local good = makeArchive(base .. "/iphone/data.tgz", "good")
    local lua = makeArchive(base .. "/lua/data.tgz", "lua")
    writeLock(case, true, { [P .. "/" .. A] = { sha256 = { iphone = good, lua = lua } } })
    for _, continueOnError in ipairs({ false, true }) do
        refused(collect(case, sample(P, A), { continueOnError = continueOnError }),
            P .. "/" .. A .. " (iphone)", "expected sha256 " .. good, "got " .. bad, case.storage .. "/Caches")
        check(hashCalls == 1, "hashed " .. hashCalls .. " files")
        check(not exists(case.dst .. "/" .. A .. "/data.tgz"), "refused archive left in place")
    end
end)

test("tampered cache, then the cache folder cleared", function(case)
    local server = work .. "/server.tgz"
    local good = makeArchive(server, "from the server")
    local url = "https://github.com/owner/" .. P .. "-" .. A .. "/releases/download/v1/2020.3000-iphone.tgz"
    local index = json.encode({ owner = { [P] = { [A] = { r = "v1", v = { ["2020.3000"] = { "iphone" } } } } } })
    local downloads = 0
    local extra = {
        fetch = function(u)
            if u == "https://plugins.solar2d.com/plugins.json" then return index end
            return nil, "offline"
        end,
        download = function(u, dst)
            downloads = downloads + 1
            if u ~= url then return nil, "404" end
            sh("cp " .. q(server) .. " " .. q(dst))
            return true
        end,
    }
    local cache = case.storage .. "/Caches/Solar2Directory/owner/" .. P .. "/" .. A .. "/iphone"
    write(cache .. "/info.txt", url)
    local tampered = makeArchive(cache .. "/data.tgz", "tampered")
    writeLock(case, true, { [P .. "/" .. A] = { sha256 = { iphone = good } } })
    refused(collect(case, sample(P, A), extra), "expected sha256 " .. good, "got " .. tampered,
        "delete " .. case.storage .. "/Caches")
    check(downloads == 0, "downloaded " .. downloads .. " times on a cache hit")
    check(not exists(case.dst .. "/" .. A .. "/data.tgz"), "refused archive left in place")
    sh("rm -rf " .. q(case.storage .. "/Caches"))
    passed(collect(case, sample(P, A), extra))
    check(downloads == 1, "downloaded " .. downloads .. " times after the cache was cleared")
    check(sha256(case.dst .. "/" .. A .. "/data.tgz") == good, "gathered archive is not the locked one")
end)

test("stale archive deleted before sources are tried", function(case)
    write(case.storage .. "/" .. P .. "/" .. A .. "/IgnoreMissing", "")
    makeArchive(case.dst .. "/" .. A .. "/data.tgz", "stale")
    writeLock(case, false, {})
    passed(collect(case, sample(P, A)))
    check(not exists(case.dst .. "/" .. A .. "/data.tgz"), "stale archive left in place")
end)

test("unlisted dependency: refused when strict, accepted when not", function(case)
    local dep = "plugin.dependency"
    local good = storageArchive(case, "iphone", "good", { [dep] = P })
    local depHash = makeArchive(case.storage .. "/" .. P .. "/" .. dep .. "/iphone/data.tgz", "dependency")
    writeLock(case, true, { [P .. "/" .. A] = { sha256 = { iphone = good } } })
    local result = collect(case, sample(P, A))
    refused(result, P .. "/" .. dep .. " (iphone)", "none, the lock is strict", "got " .. depHash)
    local hint = ". If the archive is right, add its sha256 to the lock"
    result = tostring(result)
    check(result:sub(-#hint) == hint, "refusal does not end with '" .. hint .. "': " .. result)
    check(not result:find("Caches", 1, true), "refusal names the Caches folder: " .. result)
    check(not exists(case.dst .. "/" .. dep .. "/data.tgz"), "refused dependency left in place")
    writeLock(case, false, { [P .. "/" .. A] = { sha256 = { iphone = good } } })
    passed(collect(case, sample(P, A)))
    check(exists(case.dst .. "/" .. dep .. "/data.tgz"), "dependency not gathered")
end)

test("lua fallback platform", function(case)
    local lua = storageArchive(case, "lua", "lua")
    writeLock(case, true, { [P .. "/" .. A] = { sha256 = { lua = lua } } })
    passed(collect(case, sample(P, A)))
    check(sha256(case.dst .. "/" .. A .. "/data.tgz") == lua, "lua archive not gathered")
    writeLock(case, true, { [P .. "/" .. A] = { sha256 = { iphone = lua, lua = string.rep("0", 64) } } })
    refused(collect(case, sample(P, A)), P .. "/" .. A .. " (lua)", "got " .. lua)
end)

test("listed plugin with no archive: refused when strict, accepted when not", function(case)
    write(case.storage .. "/" .. P .. "/" .. A .. "/IgnoreMissing", "")
    local hash = string.rep("a", 64)
    writeLock(case, true, { [P .. "/" .. A] = { sha256 = { iphone = hash } } })
    refused(collect(case, sample(P, A)), P .. "/" .. A .. ": no archive was gathered", "sha256 for iphone")
    writeLock(case, false, { [P .. "/" .. A] = { sha256 = { iphone = hash } } })
    passed(collect(case, sample(P, A)))
    writeLock(case, true, { [P .. "/" .. A] = { sha256 = { android = hash } } })
    passed(collect(case, sample(P, A)))
end)

test("entry outside this run is ignored", function(case)
    local good = storageArchive(case, "iphone", "good")
    writeLock(case, true, {
        [P .. "/" .. A] = { sha256 = { iphone = good } },
        [P .. "/plugin.other"] = { sha256 = { iphone = string.rep("b", 64), lua = string.rep("c", 64) } },
    })
    passed(collect(case, sample(P, A)))
end)

test("bad lock files fail the build", function(case)
    storageArchive(case, "iphone", "good")
    local bad = {
        { "missing", nil },
        { "not JSON", "{" },
        { "format 2", '{"format": 2, "strict": true, "plugins": {}}' },
        { "no format", '{"strict": true, "plugins": {}}' },
        { "format as text", '{"format": "1", "strict": true, "plugins": {}}' },
        { "plugins not an object", '{"format": 1, "strict": true, "plugins": 3}' },
        { "a list", "[1]" },
        { "empty", "" },
    }
    for i, item in ipairs(bad) do
        current = case.name .. " (" .. item[1] .. ")"
        lockVariable = case.dir .. "/bad" .. i .. ".json"
        if item[2] then write(lockVariable, item[2]) end
        refused(collect(case, sample(P, A)), lockVariable)
        check(hashCalls == 0, "hashed " .. hashCalls .. " files")
        check(not exists(case.dst .. "/" .. A .. "/data.tgz"), "archive gathered")
    end

    current = case.name .. " (a folder)"
    lockVariable = case.dir
    refused(collect(case, sample(P, A)), "cannot read " .. case.dir)

    current = case.name .. " (a symlink loop)"
    lockVariable = case.dir .. "/loop"
    sh("ln -s " .. q(lockVariable) .. " " .. q(lockVariable))
    refused(collect(case, sample(P, A)), "cannot read " .. lockVariable)

    current = case.name .. " (unreadable)"
    lockVariable = case.dir .. "/unreadable.json"
    write(lockVariable, '{"format": 1, "strict": true, "plugins": {}}')
    sh("chmod 000 " .. q(lockVariable))
    if exists(lockVariable) then
        print("SKIP " .. current .. ": the file is still readable (running as root?)")
    else
        refused(collect(case, sample(P, A)), "cannot read " .. lockVariable)
    end
end)

test("a build with no hash function refuses the lock", function(case)
    local good = storageArchive(case, "iphone", "good")
    writeLock(case, true, { [P .. "/" .. A] = { sha256 = { iphone = good } } })
    local collector = dofile(collectorPath)
    pluginCollector_sha256 = nil
    refused(collector.collect({
        pluginPlatform = "iphone", build = "3736", destinationDirectory = case.dst, pluginStorage = case.storage,
        plugins = sample(P, A), fetch = offline, download = offline,
    }), "cannot hash", case.lock)
end)

for _, t in ipairs(tests) do
    local before = failures
    current = t.name
    local ok, err = pcall(t.run, newCase(t.name))
    current = t.name
    if not ok then check(false, "raised " .. tostring(err)) end
    if failures == before then print("PASS " .. t.name) end
end

print(string.format("%d cases, %d failed checks", cases, failures))
os.exit(failures == 0 and 0 or 1)
