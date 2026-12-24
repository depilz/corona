-- Patterns with many repeat signs (* + - ?). Each one takes a level of C recursion, so a pattern with too many must
-- raise "pattern too complex" and not overflow the C stack (lua.org's bug 5.2.1-1). The limit is 2000 repeat signs;
-- captures and the length of the text do not count towards it.
local suite = require("harness")

local LIMIT, MAX_CAPTURES = 2000, 32

local function isTooComplex(text, pattern)
	local ok, message = pcall(string.find, text, pattern)
	return not ok and message:find("pattern too complex", 1, true) ~= nil
end

local function matchesAll(text, pattern)
	local first, last = string.find(text, pattern)
	return first == 1 and last == #text
end

suite.run(function()
	suite.check("million.tooComplex", isTooComplex("", ("x*"):rep(1000000)))

	-- Chosen so that no pattern tries more than one way to share the text among its repeat signs.
	local items = { star = "x*", minus = "x-", optional = "x?", plus = "a+b+" }
	for name, item in pairs(items) do
		local text = (name == "plus" and "ab" or "xx"):rep(LIMIT / 2)
		local atLimit = item:rep(LIMIT * 2 / #item)
		suite.check(name .. ".atLimit", matchesAll(text, "^" .. atLimit .. "$"))
		suite.check(name .. ".overLimit", isTooComplex(text .. text:sub(1, 1), "^" .. atLimit .. item:sub(1, 2) .. "$"))

		local inCaptures = ("("):rep(MAX_CAPTURES) .. atLimit .. (")"):rep(MAX_CAPTURES)
		local captures = { string.find(text, "^" .. inCaptures .. "$") }
		suite.check(name .. ".inCaptures", #captures == 2 + MAX_CAPTURES and captures[#captures] == text)
	end
	suite.check("none.atLimit", matchesAll("", ("x*"):rep(LIMIT)))
	suite.check("none.overLimit", isTooComplex("", ("x*"):rep(LIMIT + 1)))

	-- A failed or finished match gives its levels back: this one goes to the limit at five places of the text.
	suite.check("retries", (string.find("bbbba", ("x*"):rep(LIMIT) .. "a")))
	-- The capture opens and fails at every "b" before the "c", which must not raise the limit.
	suite.check("retries.overLimit", isTooComplex(("b"):rep(5000) .. "c", "(b?)c" .. ("x*"):rep(LIMIT + 1)))
	local _, replaced = string.gsub(("ab "):rep(5000), "(%a+)%s*", "%1")
	suite.check("gsub.count", replaced)
	local words = 0
	for _ in string.gmatch(("ab "):rep(5000), "%a+%s*") do
		words = words + 1
	end
	suite.check("gmatch.count", words)

	suite.check("gsub.tooComplex", not pcall(string.gsub, "", ("x*"):rep(LIMIT + 1), ""))
	suite.check("gmatch.tooComplex", not pcall(string.gmatch("", ("x*"):rep(LIMIT + 1))))

	suite.check("longText", matchesAll(("a"):rep(1000000) .. "b", "^a*b?.-$"))
	suite.check("captures", table.concat({ string.match("key = value", "^(%w+)%s*=%s*(%w+)$") }, ","))
	suite.check("positions", table.concat({ string.match("hello", "()ll()") }, ","))
	suite.check("callback", (string.gsub("a1b2", "(%a)(%d)", function(letter, digit)
		return (string.gsub(digit .. letter, "%d+", "<%0>"))
	end)))
end)
