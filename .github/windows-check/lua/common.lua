-- Shared by the cases. A case runs in any Lua 5.1 whose require finds lfs, socket and mime:
--     <lua> <case.lua> <empty work folder>
-- Prints CHECK name=value lines and, last, DONE <number of lines>.
local M = {}
local count = 0

M.windows = package.config:sub(1, 1) == "\\"

function M.workFolder(first)
	local folder = first or (arg and arg[1]) or (system and system.pathForFile("", system.TemporaryDirectory))
		or os.getenv("CASE_WORK")
	assert(folder, "give an empty work folder")
	M.root = folder:gsub("\\", "/"):gsub("/+$", "")
	return M.root
end

local function text(value)
	if type(value) == "table" or type(value) == "userdata" or type(value) == "function" then
		return type(value)
	end
	value = tostring(value)
	if M.root then
		value = value:gsub("\\", "/"):gsub(M.root:gsub("%p", "%%%0"), "ROOT")
	end
	return (value:gsub("[%c\127-\255]", function(c) return ("\\%03d"):format(c:byte()) end))
end

function M.check(name, value)
	count = count + 1
	print("CHECK " .. name .. "=" .. text(value))
end

-- Every result of a call on one line, with their number first.
function M.results(name, ...)
	local values = { select("#", ...) }
	for i = 1, select("#", ...) do
		values[#values + 1] = text((select(i, ...)))
	end
	count = count + 1
	print("CHECK " .. name .. "=" .. table.concat(values, " | "))
end

function M.done()
	print("DONE " .. count)
end

return M
