-- Checks the iOS packager's launch-screen warning: an app without
-- UILaunchStoryboardName in build.settings gets the warning (UILaunchImages
-- alone is not enough), an app with it does not, and packaging goes on in
-- every case.
--
-- Run from anywhere with the installed Lua:
--   lua .github/template-guards/launch-screen-test.lua
--
-- It loads the real platform/resources/iPhonePackageApp.lua with stubbed
-- json, lfs and CoronaPListSupport modules and a stubbed os.execute, so no
-- command runs, then drives iPhonePostPackage() until the packager starts
-- copying the app resources, the step right after the check.

local scriptDir = arg[0]:match("^(.*)/") or "."
local packager = scriptDir .. "/../../platform/resources/iPhonePackageApp.lua"
local STOP = "launch-screen-test: stop after the check"

local realExecute, realPrint = os.execute, print

local srcAssets = os.tmpname()
os.remove(srcAssets)
assert(realExecute("mkdir -p '" .. srcAssets .. "'"), "cannot create " .. srcAssets)

-- Stubs: the packager's modules, and an os.execute that runs nothing and
-- returns a numeric success the way the packager's own Lua does.
package.preload["json"] = function() return {} end
package.preload["lfs"] = function() return {} end
package.preload["CoronaPListSupport"] = function()
	return { captureCommandOutput = function() return "" end }
end
os.execute = function() return 0 end

local printed
print = function(...)
	local line = table.concat({...}, "\t")
	table.insert(printed, line)
	if line == "Building: Copying app resources" then
		error(STOP, 0)
	end
end

printed = {}
dofile(packager)

-- Packages an app whose build.settings has the given iphone.plist body and
-- returns its launch-screen warning, or nil when it printed none.
local function launchWarning(plistBody)
	local f = assert(io.open(srcAssets .. "/build.settings", "w"))
	f:write("settings = { iphone = { plist = { " .. plistBody .. " } } }\n")
	f:close()

	printed = {}
	local ok, err = pcall(iPhonePostPackage, {
		srcAssets = srcAssets, tmpDir = srcAssets, dstDir = srcAssets,
		dstFile = "App", bundledisplayname = "App", targetDevice = 0,
	})
	if ok or err ~= STOP then
		error("packaging stopped before copying resources: " .. tostring(err), 0)
	end
	for _, line in ipairs(printed) do
		if line:find("^WARNING: iOS builds require a launch storyboard") then
			return line
		end
	end
	return nil
end

local cases = {
	{ "UILaunchImages alone", 'UILaunchImages = { { ["UILaunchImageName"] = "Default" } }', true },
	{ "neither key", '', true },
	{ "UILaunchStoryboardName", 'UILaunchStoryboardName = "LaunchScreen"', false },
	{ "both keys", 'UILaunchStoryboardName = "LaunchScreen", UILaunchImages = {}', false },
}

local failures = 0
for _, case in ipairs(cases) do
	local name, plistBody, wantWarning = case[1], case[2], case[3]
	local ok, warning = pcall(launchWarning, plistBody)
	local pass = ok and ((warning ~= nil) == wantWarning)
	if not pass then
		failures = failures + 1
	end
	realPrint(string.format("%s: %s (%s)", pass and "PASS" or "FAIL", name,
		not ok and tostring(warning) or (warning and "warned" or "no warning")))
end

realExecute("rm -rf '" .. srcAssets .. "'")
realPrint(string.format("%d of %d cases passed", #cases - failures, #cases))
os.exit(failures == 0 and 0 or 1)
