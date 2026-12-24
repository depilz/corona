-- String comparison in a locale whose collation treats strings of different lengths as equal. After such a pair and a
-- "\0", the comparison must go on at the right place of each string. Without the fix it takes the length of one for
-- both, reads past the end of the shorter one and gives a wrong order (lua.org's bug 5.4.6, "Read overflow in
-- 'l_strcmp'").
local suite = require("harness")

suite.run(function()
	suite.check("locale.set", os.setlocale("en_US.UTF-8") ~= nil)

	-- U+2FFE (3 bytes) and U+0080 (2 bytes) have no weight in this locale.
	local long, short = "\226\191\190", "\194\128"
	for _, count in ipairs({ 1, 100, 100000 }) do
		local a, b = long:rep(count), short:rep(count)
		local name = "count" .. count
		suite.check(name .. ".less", a .. "\0" < b .. "\0")
		suite.check(name .. ".lessOrEqual", a .. "\0" <= b .. "\0")
		suite.check(name .. ".greater", a .. "\0" > b .. "\0")
		suite.check(name .. ".tailLess", a .. "\0a" < b .. "\0b")
		suite.check(name .. ".tailGreater", a .. "\0b" > b .. "\0a")
		suite.check(name .. ".prefixLess", a < b .. "\0")
		suite.check(name .. ".prefixGreater", a .. "\0" > b)
	end

	suite.check("plain.less", "a" < "b")
	suite.check("zeros.less", "a\0a" < "a\0b")
	suite.check("zeros.shorterLess", "a\0" < "a\0\0")

	suite.check("locale.restored", os.setlocale("C"))
end)
