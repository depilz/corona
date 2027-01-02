-- iOS link flag cases for the template link (tools/buildsys-ios/libtemplate), the xcconfig of native projects
-- (tools/CoronaBuilder/BuilderPluginDownloader.lua) and the build.settings check, run by run.sh on the
-- engine's own Lua 5.1.
-- Usage: HOME=<private folder> lua cases.lua <libtemplate folder> <platform/resources folder>
--        <scratch folder holding lua> <tools/CoronaBuilder folder>
--
-- Every shell call of the Builder is stubbed: Xcode answers with made-up paths and the link commands are
-- recorded, not run. Commands are only compared with commands of the same tree, never with recorded text,
-- so a change to the default flags or frameworks does not break the cases. The same goes for the native
-- xcconfig, whose plugin download is stubbed.

local libtemplate, resources, work, coronaBuilder = arg[1], arg[2], arg[3], arg[4]
package.path = libtemplate .. "/?.lua;" .. resources .. "/?.lua;" .. package.path

local FLAG = "-Xlinker -undefined -Xlinker dynamic_lookup"
local DEVELOPER = "/Developer"
local COMPILER = DEVELOPER .. "/usr/bin/clang++"

local function q(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
local function sh(cmd) assert(os.execute(cmd) == 0, cmd) end

local function write(path, text)
    sh("mkdir -p " .. q(path:match("^(.*)/")))
    local f = assert(io.open(path, "wb"))
    f:write(text)
    f:close()
end

local function replacePlain(s, old, new)
    local out, from = {}, 1
    while true do
        local i, j = s:find(old, from, true)
        if not i then break end
        out[#out + 1] = s:sub(from, i - 1) .. new
        from = j + 1
    end
    return table.concat(out) .. s:sub(from)
end

-- The stand-in for every shell call: Xcode questions get made-up answers, everything else succeeds silently.
local recorded
local BuilderUtils = require "BuilderUtils"
BuilderUtils.execute = function(cmd)
    if recorded then recorded[#recorded + 1] = cmd end
    if cmd:find("^xcode%-select") then return 0, DEVELOPER, cmd end
    local sdk, question = cmd:match("^xcrun %-%-sdk (%S+) (.-) 2>/dev/null$")
    if question == "--show-sdk-version" then return 0, "26.0", cmd end
    if question == "--show-sdk-path" then return 0, "/SDKs/" .. sdk, cmd end
    if question == "--show-sdk-platform-path" then return 0, "/Platforms/" .. sdk, cmd end
    if question then return 0, DEVELOPER .. "/usr/bin/" .. question:match("(%S+)$"), cmd end
    return 0, "", cmd
end

-- A fresh Builder links the template with the given plugins ({ folder = "metadata plugin table as Lua text" }).
-- Returns the recorded link commands and the printed log, with the build folder written as BUILD.
local builds = 0
local function link(sdk, settings, plugins)
    builds = builds + 1
    local dir = work .. "/build" .. builds
    sh("mkdir -p " .. q(dir .. "/plugins") .. " " .. q(dir .. "/app") .. " " .. q(dir .. "/tmp"))
    for name, plugin in pairs(plugins or {}) do
        write(dir .. "/plugins/" .. name .. "/metadata.lua", "return { plugin = " .. plugin .. " }\n")
    end

    package.loaded.Builder, package.loaded.Defaults = nil, nil
    recorded = {}
    local lines = {}
    local realPrint = print
    print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
        lines[#lines + 1] = table.concat(parts, "\t")
    end
    local ok, builder = pcall(require, "Builder")
    local err
    if ok then
        ok, err = pcall(builder.build, builder, {
            dstDir = dir .. "/app", dstName = "App", dstPath = dir .. "/app/App",
            librarySearchPaths = { dir .. "/plugins/libtemplate" }, pluginsDir = dir .. "/plugins",
            sdkType = sdk, tmpDir = dir .. "/tmp", settings = settings,
        })
    else
        err = builder
    end
    print = realPrint

    local links = {}
    for _, cmd in ipairs(recorded) do
        if cmd:find('"' .. COMPILER .. '"', 1, true) then links[#links + 1] = replacePlain(cmd, dir, "BUILD") end
    end
    recorded = nil
    return {
        ok = ok, err = err, links = links, log = replacePlain(table.concat(lines, "\n"), dir, "BUILD"),
        defaultFlags = ok and builder.defaults.options.flags or {},
    }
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

-- The one link command of a build; "" when there is none.
local function command(build)
    check(build.ok, "the build raised " .. tostring(build.err))
    check(#build.links == 1, "expected one link command, got " .. #build.links)
    return build.links[1] or ""
end

-- Two empty commands are never equal: an empty comparison is a failure.
local function compared(a, b)
    return check(a ~= "" and b ~= "", "a link command is empty, nothing was compared")
end

local function same(a, b, what)
    if compared(a, b) then check(a == b, what .. ": the commands differ\n    " .. a .. "\n    " .. b) end
end

-- b must be a minus exactly the four words of the flag.
local function withoutFlag(a, b, what)
    if not compared(a, b) then return end
    local i, j = a:find(" " .. FLAG, 1, true)
    if not check(i and not a:find(FLAG, j + 1, true), what .. ": today's command does not carry the flag once: " .. a) then
        return
    end
    check(a:sub(1, i - 1) .. a:sub(j + 1) == b, what .. ": not today's command minus the flag\n    " .. a .. "\n    " .. b)
end

local function iphone(key)
    return { iphone = { plist = { MinimumOSVersion = "15.0" }, allowUndefinedSymbols = key } }
end

local PLAIN = "{ format = 'staticLibs', staticLibs = { 'plugin_plain' }, frameworks = { 'CoreHaptics' } }"
local ASKS = "{ format = 'staticLibs', staticLibs = { 'plugin_asks' }, allowUndefinedSymbols = true }"
local ASKS_AS_TEXT = "{ format = 'staticLibs', staticLibs = { 'plugin_asks' }, allowUndefinedSymbols = 'true' }"
local ASKED = "Undefined symbols stay allowed, a plugin asks for it: BUILD/plugins/plugin.asks"

local tests = {}
local function test(name, run) tests[#tests + 1] = { name = name, run = run } end

for _, sdk in ipairs({ "iphoneos", "iphonesimulator" }) do
    local plain = { ["plugin.plain"] = PLAIN }
    local both = { ["plugin.plain"] = PLAIN, ["plugin.asks"] = ASKS }

    test(sdk .. ": key absent, true, a string or a number give today's command", function()
        local today = command(link(sdk, iphone(nil), plain))
        check(today:find(FLAG, 1, true), "today's command has no " .. FLAG .. ": " .. today)
        for _, key in ipairs({ true, "false", 0 }) do
            same(today, command(link(sdk, iphone(key), plain)), "allowUndefinedSymbols = " .. string.format("%q", tostring(key)))
        end
        same(command(link(sdk, nil, plain)), command(link(sdk, { iphone = {} }, plain)), "no settings against an empty iphone table")
    end)

    test(sdk .. ": false takes away exactly the flag and leaves the defaults alone", function()
        local today = command(link(sdk, iphone(nil), plain))
        local off = link(sdk, iphone(false), plain)
        withoutFlag(today, command(off), "allowUndefinedSymbols = false")
        local kept = false
        for _, flag in ipairs(off.defaultFlags) do kept = kept or flag == FLAG end
        check(kept, "the default flags lost " .. FLAG)
        check(not off.log:find("a plugin asks", 1, true), "logged a plugin's ask with none asking")
    end)

    test(sdk .. ": a plugin that asks puts the flag back for the whole app and is named", function()
        local today = link(sdk, iphone(nil), both)
        local asked = link(sdk, iphone(false), both)
        same(command(today), command(asked), "false with a plugin that asks")
        check(asked.log:find(ASKED, 1, true), "the log does not name the plugin that asks:\n" .. asked.log)
    end)

    test(sdk .. ": a plugin's ask other than true is not an ask", function()
        local plugins = { ["plugin.plain"] = PLAIN, ["plugin.asks"] = ASKS_AS_TEXT }
        withoutFlag(command(link(sdk, iphone(nil), plugins)), command(link(sdk, iphone(false), plugins)), "ask given as text")
    end)
end

-- Native projects: the plugin download writes one made-up plugin per SDK, whose metadata is asks[platform]
-- (the platform folder is "iphone" for the device and "iphone-sim" for the Simulator), or PLAIN.
local asks = {}
package.loaded.builder = { download = function() end, fetch = function() end }
package.loaded.CoronaBuilderPluginCollector = {
    collect = function(params)
        local src = work .. "/native-src/" .. params.pluginPlatform
        write(src .. "/metadata.lua", "return { plugin = " .. (asks[params.pluginPlatform] or PLAIN) .. " }\n")
        local dst = params.destinationDirectory .. "plugin.sample"
        sh("mkdir -p " .. q(dst) .. " && /usr/bin/tar -czf " .. q(dst .. "/data.tgz") .. " -C " .. q(src) .. " metadata.lua")
    end,
}
dofile(coronaBuilder .. "/BuilderPluginDownloader.lua")
local NATIVE_PLUGINS = os.getenv("HOME") .. "/Library/Application Support/Corona/Native Plugins/"

-- The xcconfig and the printed log of a native project with the given settings table text and plugin asks.
local natives = 0
local function native(settingsText, pluginAsks, forceLoad)
    natives = natives + 1
    local dir = work .. "/native" .. natives
    write(dir .. "/build.settings", "settings = " .. settingsText .. "\n")
    asks = pluginAsks or {}
    local lines = {}
    local realPrint = print
    print = function(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
        lines[#lines + 1] = table.concat(parts, "\t")
    end
    local ok, rc = pcall(DownloadPluginsMain, { "download", "ios", dir .. "/build.settings", dir .. "/out.xcconfig", forceLoad }, nil, "2100", "9999")
    print = realPrint
    local log = replacePlain(table.concat(lines, "\n"), NATIVE_PLUGINS, "PLUGINS/")
    check(ok and (rc or 0) == 0, "the xcconfig run failed: " .. tostring(rc) .. "\n" .. log)
    local f = io.open(dir .. "/out.xcconfig", "rb")
    local text = f and f:read("*all") or ""
    if f then f:close() end
    return text, log
end

-- The xcconfig text minus the flag on the lines of one SDK, which must carry it exactly once.
local function strip(text, sdk)
    local prefix = "OTHER_LDFLAGS[sdk=" .. sdk .. "*] ="
    local out, found = {}, 0
    for line in text:gmatch("[^\n]*\n?") do
        if line:sub(1, #prefix) == prefix and line:find(" " .. FLAG, 1, true) then
            found = found + 1
            line = replacePlain(line, " " .. FLAG, "")
        end
        out[#out + 1] = line
    end
    check(found == 1, "today's xcconfig carries the flag " .. found .. " times for " .. sdk .. ":\n" .. text)
    return table.concat(out)
end

local function nativeSettings(section, key)
    return "{ " .. section .. " = { allowUndefinedSymbols = " .. key .. " }, plugins = { ['plugin.sample'] = { publisherId = 'com.example' } } }"
end

local NATIVE_ASKED = "Undefined symbols stay allowed, a plugin asks for it: PLUGINS/"

for _, forceLoad in ipairs({ false, "--force-load" }) do
    local mode = "native" .. (forceLoad and " " .. forceLoad or "")
    local function today(pluginAsks) return native(nativeSettings("iphone", "nil"), pluginAsks, forceLoad) end

    test(mode .. ": key absent, no iphone table, true, a string or a number give today's xcconfig", function()
        local base = today()
        strip(strip(base, "iphoneos"), "iphonesimulator")
        same(base, native("{ plugins = { ['plugin.sample'] = { publisherId = 'com.example' } } }", nil, forceLoad), "no iphone table")
        for _, key in ipairs({ "true", "'false'", "0" }) do
            same(base, native(nativeSettings("iphone", key), nil, forceLoad), "allowUndefinedSymbols = " .. key)
        end
    end)

    test(mode .. ": false takes away exactly the flag for device and Simulator, also under settings.ios", function()
        local expected = strip(strip(today(), "iphoneos"), "iphonesimulator")
        local off, log = native(nativeSettings("iphone", "false"), nil, forceLoad)
        same(expected, off, "allowUndefinedSymbols = false")
        check(not log:find("a plugin asks", 1, true), "logged a plugin's ask with none asking")
        local viaIos = "{ ios = { allowUndefinedSymbols = false }, iphone = { allowUndefinedSymbols = true }, "
            .. "plugins = { ['plugin.sample'] = { publisherId = 'com.example' } } }"
        same(expected, native(viaIos, nil, forceLoad), "settings.ios with false over settings.iphone with true")
    end)

    test(mode .. ": a plugin that asks keeps the flag for its SDK only and is named", function()
        for platform, other in pairs({ iphone = "iphonesimulator", ["iphone-sim"] = "iphoneos" }) do
            local pluginAsks = { [platform] = ASKS }
            local text, log = native(nativeSettings("iphone", "false"), pluginAsks, forceLoad)
            same(strip(today(pluginAsks), other), text, "false with a plugin that asks in " .. platform)
            check(log:find(NATIVE_ASKED .. platform .. "/com.example_plugin.sample", 1, true),
                "the log does not name the plugin that asks in " .. platform .. ":\n" .. log)
        end
    end)

    test(mode .. ": a plugin's ask other than true is not an ask", function()
        local pluginAsks = { iphone = ASKS_AS_TEXT, ["iphone-sim"] = ASKS_AS_TEXT }
        local expected = strip(strip(today(pluginAsks), "iphoneos"), "iphonesimulator")
        same(expected, native(nativeSettings("iphone", "false"), pluginAsks, forceLoad), "ask given as text")
    end)
end

-- Runs the engine's build.settings check on a settings file; returns its output and exit status.
local function validate(name, text)
    local path = work .. "/" .. name .. ".settings"
    write(path, text)
    local p = io.popen("cd " .. q(resources) .. " && LUA_PATH=" .. q(resources .. "/?.lua") .. " " .. q(work .. "/lua")
        .. " ValidateSettings.lua " .. q(path) .. " valid_build_settings 2>&1; echo status=$?")
    local out = p:read("*all")
    p:close()
    return out
end

test("the settings check accepts the key and still warns about an unknown one", function()
    for _, value in ipairs({ "false", "true" }) do
        local out = validate("key-" .. value, "settings = { iphone = { allowUndefinedSymbols = " .. value .. " } }\n")
        check(out == "status=0\n", "allowUndefinedSymbols = " .. value .. " is not accepted silently: " .. out)
    end
    local out = validate("unknown", "settings = { iphone = { allowUndefinedLinks = false } }\n")
    check(out:find("unrecognized key: settings.iphone.allowUndefinedLinks", 1, true),
        "an unknown key is not reported, so the check did not run: " .. out)
end)

for _, t in ipairs(tests) do
    local before = failures
    current = t.name
    local ok, err = pcall(t.run)
    if not ok then check(false, "raised " .. tostring(err)) end
    if failures == before then print("PASS " .. t.name) end
end

print(string.format("%d cases, %d failed checks", #tests, failures))
os.exit(failures == 0 and 0 or 1)
