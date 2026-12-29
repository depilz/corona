-- Debugger repro: start controller.py first, then run this project (usage at the top of controller.py).
local ok, env = pcall(require, "smoke_env") -- one line the runner writes: return { host = "127.0.0.1", port = 8172 }
if not ok then env = {} end

local okDebugger, mobdebug = pcall(require, "mobdebug")
if okDebugger then mobdebug.start(env.host or "127.0.0.1", env.port or 8172) end

local function add(a, b)
	return a + b
end

local first = 20
local second = 22
local total = add(first, second)
print("total = " .. total)

os.exit(0)
