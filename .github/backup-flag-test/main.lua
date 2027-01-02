-- native.setSync and native.getSync with iCloudBackup on a file and a folder in the Documents directory. run.sh runs
-- this case twice, checking the items with NSURL after each run. Phase "exclude" creates the items and excludes the
-- file and the folder from backups. Between the runs, run.sh writes the com.apple.MobileBackup attribute that older
-- versions wrote on the file and on a third item. Phase "include" checks that getSync reads that attribute and that
-- including an item clears both. Prints "path <item> <full path>" per item, one FAIL line per failed check, then
-- "backup-flag-test: PASS" or "backup-flag-test: FAIL", and exits 0 or 1.

local lfs = require("lfs")
local phase = require("mode").phase

local DIR = system.DocumentsDirectory
local FILE, FOLDER, OLD, MISSING = "backup-flag-file.txt", "backup-flag-folder", "backup-flag-old.txt", "backup-flag-missing.txt"

local failures = 0

local function fail(label, detail)
	failures = failures + 1
	print("FAIL " .. label .. ": " .. detail)
end

-- Checks that a setSync or getSync call returned want and no error, or, when want is nil, nothing and an error string.
local function expect(label, want, value, err)
	if want == nil then
		if value ~= nil and value ~= false or type(err) ~= "string" then
			fail(label, "got " .. tostring(value) .. ", " .. tostring(err) .. "; expected a failure with an error string")
		end
	elseif value ~= want or err ~= nil then
		fail(label, "got " .. tostring(value) .. ", " .. tostring(err) .. "; expected " .. tostring(want) .. ", nil")
	end
end

local function exclude(name, excluded, wantOk)
	local ok, err = native.setSync(name, DIR, { iCloudBackup = not excluded })
	expect("setSync " .. name .. " iCloudBackup=" .. tostring(not excluded), wantOk, ok, err)
end

local function backedUp(name, want)
	local value, err = native.getSync(name, DIR, { key = "iCloudBackup" })
	expect("getSync " .. name, want, value, err)
end

if phase == "exclude" then
	local file = io.open(system.pathForFile(FILE, DIR), "w")
	file:write("backup flag")
	file:close()
	file = io.open(system.pathForFile(OLD, DIR), "w")
	file:write("backup flag")
	file:close()
	lfs.mkdir(system.pathForFile(FOLDER, DIR))

	for _, name in ipairs({ FILE, FOLDER, OLD }) do
		backedUp(name, true)
	end
	exclude(FILE, true, true)
	exclude(FOLDER, true, true)
	backedUp(FILE, false)
	backedUp(FOLDER, false)
	backedUp(OLD, true)

	-- A failure returns nil and an error, never a value.
	backedUp(MISSING, nil)
	exclude(MISSING, true, nil)
else
	-- run.sh wrote the old attribute on FILE and OLD; FILE also carries the flag.
	backedUp(OLD, false)
	backedUp(FILE, false)
	for _, name in ipairs({ FILE, FOLDER, OLD }) do
		exclude(name, false, true)
		backedUp(name, true)
	end
end

for _, name in ipairs({ FILE, FOLDER, OLD }) do
	print("path " .. name .. " " .. system.pathForFile(name, DIR))
end
print("backup-flag-test: " .. (failures == 0 and "PASS" or "FAIL"))
os.exit(failures == 0 and 0 or 1)
