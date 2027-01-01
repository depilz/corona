-- SQLite through lsqlite3. With no argument: the whole round trip in memory and in a file. write=<file> makes the
-- database another version will read; read=<file> reads one and prints what is in it, so the same golden serves every
-- writer. writeSaved=<folder> and readSaved=<folder> do the same with the files that 3.55.0 reads in another way than the
-- 3.19.0 that wrote them.
local suite = require("harness")
local sqlite3 = require("lsqlite3")

local ROOT = system.pathForFile("", system.TemporaryDirectory)
local ROWS = 500

local function quoted(value)
	if type(value) == "string" then
		return (value:gsub("[%c\128-\255]", function(c)
			return ("\\x%02x"):format(c:byte())
		end))
	end
	return tostring(value)
end

local function results(name, ...)
	suite.check(name .. ".count", select("#", ...))
	for i = 1, select("#", ...) do
		local value = (select(i, ...))
		suite.check(name .. "." .. i, type(value) == "userdata" and "userdata" or value)
	end
end

local function rows(db, query)
	local lines = {}
	for row in db:rows(query) do
		local values = {}
		for i = 1, #row do
			values[i] = quoted(row[i])
		end
		lines[#lines + 1] = table.concat(values, ",")
	end
	return table.concat(lines, ";")
end

local function run(db, sql)
	local code = db:exec(sql)
	assert(code == sqlite3.OK, sql .. ": " .. tostring(db:errmsg()))
end

local function fill(db)
	run(db, [[
		CREATE TABLE kinds (id INTEGER PRIMARY KEY AUTOINCREMENT, whole INTEGER, real REAL, text TEXT, bytes BLOB);
		CREATE TABLE words (word TEXT PRIMARY KEY COLLATE NOCASE, count INTEGER NOT NULL DEFAULT 1) WITHOUT ROWID;
		CREATE INDEX kindsByText ON kinds (text) WHERE text IS NOT NULL;
		CREATE VIEW long AS SELECT id, length(text) AS size FROM kinds WHERE length(text) > 3;
		CREATE TRIGGER counted AFTER INSERT ON kinds WHEN new.text IS NOT NULL BEGIN
			UPDATE words SET count = count + 1 WHERE word = new.text; END;
		INSERT INTO words (word) VALUES ('alpha'), ('beta'), ('gamma');
		PRAGMA user_version = 7;
	]])
	local insert = assert(db:prepare("INSERT INTO kinds (whole, real, text, bytes) VALUES (?, ?, ?, ?)"))
	local function add(whole, real, text, bytes)
		insert:reset()
		insert:bind(1, whole)
		insert:bind(2, real)
		insert:bind(3, text)
		if bytes then
			insert:bind_blob(4, bytes)
		else
			insert:bind(4, nil)
		end
		assert(insert:step() == sqlite3.DONE, db:errmsg())
	end
	add(1, 0.5, "alpha", "a\0b\255")
	add(-2147483648, -1.25e300, "\195\145and\195\186 \230\151\165 \240\159\152\128", "")
	add(4503599627370497, 1 / 3, "ALPHA", nil)
	add(nil, nil, nil, nil)
	run(db, "BEGIN")
	for i = 1, ROWS do
		add(i, i / 8, "row " .. i, ("x"):rep(i))
	end
	run(db, "COMMIT")
	insert:finalize()
end

local function checkContent(db)
	suite.check("content.kinds", rows(db, "SELECT id, whole, text, hex(bytes) FROM kinds WHERE id <= 4 ORDER BY id"))
	suite.check("content.real", rows(db, "SELECT real = 0.5, real = -1.25e300, real = 1.0 / 3 FROM kinds WHERE id <= 4 ORDER BY id"))
	suite.check("content.words", rows(db, "SELECT word, count FROM words ORDER BY word"))
	suite.check("content.rows", rows(db, "SELECT count(*), sum(whole), sum(length(bytes)) FROM kinds WHERE id > 4"))
	suite.check("content.view", rows(db, "SELECT count(*), max(size) FROM long"))
	suite.check("content.index", rows(db, "SELECT id FROM kinds WHERE text = 'row 77'"))
	suite.check("content.schema", rows(db, "SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name"))
	suite.check("content.userVersion", rows(db, "PRAGMA user_version"))
	suite.check("content.integrity", rows(db, "PRAGMA integrity_check"))
end

local function checkErrors(db)
	results("error.syntax", db:exec("SELEC 1"))
	suite.check("error.syntax.text", db:errmsg())
	results("error.noTable", db:exec("SELECT * FROM missing"))
	suite.check("error.noTable.text", db:errmsg())
	results("error.unique", db:exec("INSERT INTO words (word) VALUES ('ALPHA')"))
	suite.check("error.unique.text", db:errmsg())
	suite.check("error.unique.code", db:errcode())
	results("error.notNull", db:exec("INSERT INTO words (word, count) VALUES ('delta', NULL)"))
	suite.check("error.notNull.text", db:errmsg())
	results("error.prepare", db:prepare("SELECT ("))
	suite.check("error.prepare.text", db:errmsg())
	results("error.rows", pcall(db.rows, db, "SELECT * FROM missing"))
	results("error.open", sqlite3.open(ROOT .. "/none/none.db"))
	local file = ROOT .. "/not-a-database.db"
	local handle = assert(io.open(file, "wb"))
	handle:write(("this is not a database "):rep(100))
	handle:close()
	local other = sqlite3.open(file)
	results("error.notADatabase", other:exec("SELECT * FROM sqlite_master"))
	suite.check("error.notADatabase.text", other:errmsg())
	other:close()
	os.remove(file)
end

local function checkBinding(db)
	db:create_function("twice", 1, function(context, value)
		context:result_number(value * 2)
	end)
	suite.check("binding.function", rows(db, "SELECT twice(21)"))
	db:create_aggregate("joined", 1, function(context, value)
		context:set_aggregate_data((context:get_aggregate_data() or "") .. value)
	end, function(context)
		context:result_text(context:get_aggregate_data())
	end)
	suite.check("binding.aggregate", rows(db, "SELECT joined(word) FROM (SELECT word FROM words ORDER BY word)"))
	db:create_collation("backwards", function(a, b)
		return a < b and 1 or a > b and -1 or 0
	end)
	suite.check("binding.collation", rows(db, "SELECT word FROM words ORDER BY word COLLATE backwards"))
	local statement = db:prepare("SELECT :a, @b, $c")
	statement:bind_names({ a = 1, b = "two", c = 3.5 })
	suite.check("binding.step", statement:step() == sqlite3.ROW)
	for i = 0, 2 do
		suite.check("binding.name" .. i, statement:get_value(i))
	end
	statement:finalize()
	suite.check("binding.nrows", (function()
		for row in db:nrows("SELECT count(*) AS n FROM words") do
			return row.n
		end
	end)())
	suite.check("binding.last_insert_rowid", db:last_insert_rowid())
	suite.check("binding.close", db:close())
end

-- Real numbers that SQLite itself turns into text, as values and in a TEXT column: the number of digits it writes
-- differs between SQLite versions.
local DECIMALS = { "1.23*2.34", "0.1+0.2", "1e15", "1e16", "1/3.0", "19.99+5.01", "0.29+0.57", "4.35+2.1", "47.49+0.01" }

local function checkDecimals(name, open, file)
	local db = assert(open(file))
	run(db, "CREATE TABLE decimals (n INTEGER PRIMARY KEY, value TEXT)")
	for i, expression in ipairs(DECIMALS) do
		suite.check(name .. "." .. expression, rows(db, ("SELECT (%s) || '', CAST(%s AS TEXT), printf('%%s', %s)")
			:format(expression, expression, expression)))
		run(db, ("INSERT INTO decimals VALUES (%d, %s)"):format(i, expression))
	end
	if file then
		db:close()
		db = assert(open(file))
	end
	suite.check(name .. ".column", rows(db, "SELECT value, typeof(value) FROM decimals ORDER BY n"))
	db:close()
end

-- What a query gives, or the error's text.
local function answer(db, query)
	local ok, text = pcall(rows, db, query)
	return ok and text or db:errmsg()
end

-- "ok" for a change that is made, or the error's text.
local function change(db, sql)
	return db:exec(sql) == sqlite3.OK and "ok" or db:errmsg()
end

local SAVED = {
	returning = "CREATE TABLE bag (a, returning); INSERT INTO bag VALUES (1, 2)",
	nothing = "CREATE TABLE bag (a, nothing); INSERT INTO bag VALUES (1, 2)",
	quoted = [[CREATE TABLE bag (a, "returning", "nothing"); INSERT INTO bag VALUES (1, 2, 3)]],
	default = [[CREATE TABLE player (id INTEGER PRIMARY KEY); INSERT INTO player VALUES (1), (2);
		ALTER TABLE player ADD COLUMN active BOOLEAN DEFAULT true; INSERT INTO player (id) VALUES (3)]],
	index = [[CREATE TABLE price (id INTEGER PRIMARY KEY, value REAL); INSERT INTO price (value) VALUES (0.285), (1.5);
		CREATE INDEX priceRound ON price (round(value, 2))]],
	defaultIndex = [[CREATE TABLE player (id INTEGER PRIMARY KEY); INSERT INTO player VALUES (1), (2);
		ALTER TABLE player ADD COLUMN active BOOLEAN DEFAULT true; CREATE INDEX playerActive ON player (active)]],
	check = [[CREATE TABLE visit (day TEXT, CHECK (day <= date('now'))); INSERT INTO visit VALUES ('2020-01-01')]],
}

local function writeSaved(folder)
	for name, sql in pairs(SAVED) do
		local db = assert(sqlite3.open(folder .. "/" .. name .. ".db"))
		run(db, "CREATE TABLE other (a); INSERT INTO other VALUES (1);" .. sql)
		suite.check("saved." .. name .. ".close", db:close())
	end
end

local function readSaved(folder)
	local function open(name)
		return assert(sqlite3.open(folder .. "/" .. name .. ".db"))
	end
	local db
	for _, name in ipairs({ "returning", "nothing" }) do
		db = open(name)
		suite.check("saved." .. name, answer(db, "SELECT a FROM other"))
		-- The name gets its quotes in the saved text of the table; the file is then read as any other.
		run(db, "PRAGMA writable_schema = ON")
		run(db, ([[UPDATE sqlite_master SET sql = 'CREATE TABLE bag (a, "%s")' WHERE name = 'bag']]):format(name))
		db:close()
		db = open(name)
		suite.check("saved." .. name .. ".quotesAdded", answer(db, ([[SELECT a, "%s" FROM bag]]):format(name)))
		suite.check("saved." .. name .. ".quotesAdded.integrity", answer(db, "PRAGMA integrity_check"))
		db:close()
	end
	db = open("quoted")
	suite.check("saved.quoted", answer(db, [[SELECT a, "returning", "nothing" FROM bag]]))
	db:close()
	db = open("default")
	suite.check("saved.default", answer(db, "SELECT id, active, typeof(active) FROM player ORDER BY id"))
	db:close()
	db = open("index")
	local rounded = "SELECT id FROM price %s WHERE round(value, 2) = 0.28"
	suite.check("saved.index", answer(db, rounded:format("")))
	suite.check("saved.index.notUsed", answer(db, rounded:format("NOT INDEXED")))
	suite.check("saved.index.integrity", answer(db, "PRAGMA integrity_check"))
	suite.check("saved.index.reindex", db:exec("REINDEX"))
	suite.check("saved.index.reindexed", answer(db, rounded:format("")))
	suite.check("saved.index.reindexed.integrity", answer(db, "PRAGMA integrity_check"))
	db:close()
	db = open("defaultIndex")
	local off = "UPDATE player SET active = 0 WHERE id = 1"
	suite.check("saved.defaultIndex.update", change(db, off))
	suite.check("saved.defaultIndex.delete", change(db, "DELETE FROM player WHERE id = 2"))
	suite.check("saved.defaultIndex.reindex", change(db, "REINDEX"))
	suite.check("saved.defaultIndex.reindexed.update", change(db, off))
	suite.check("saved.defaultIndex.reindexed.delete", change(db, "DELETE FROM player WHERE id = 2"))
	suite.check("saved.defaultIndex.reindexed", answer(db, "SELECT id, active FROM player"))
	suite.check("saved.defaultIndex.reindexed.integrity", answer(db, "PRAGMA integrity_check"))
	db:close()
	db = open("check")
	suite.check("saved.check", answer(db, "SELECT day FROM visit"))
	suite.check("saved.check.insert", change(db, "INSERT INTO visit VALUES ('2020-01-02')"))
	suite.check("saved.check.update", change(db, "UPDATE visit SET day = '2020-01-03' WHERE day = '2020-01-01'"))
	-- The rows go into a new table whose CHECK both versions accept.
	suite.check("saved.check.copy", change(db, [[CREATE TABLE new (day TEXT, CHECK (day <= CURRENT_DATE));
		INSERT INTO new SELECT day FROM visit; DROP TABLE visit; ALTER TABLE new RENAME TO visit]]))
	suite.check("saved.check.copied.insert", change(db, "INSERT INTO visit VALUES ('2020-01-04')"))
	suite.check("saved.check.copied.integrity", answer(db, "PRAGMA integrity_check"))
	db:close()
end

-- Each section runs on its own: an error in one is its ".completed" value, and the others still run.
local function section(name, body, ...)
	local ok, err = pcall(body, ...)
	suite.check(name .. ".completed", ok or tostring(err):gsub("^.*:%d+: ", ""))
end

suite.run(function()
	local arguments = CASE_ARGUMENTS or {}
	if arguments.write then
		local db = assert(sqlite3.open(arguments.write))
		if arguments.wal == "yes" then
			suite.check("write.wal", rows(db, "PRAGMA journal_mode = WAL"))
		end
		fill(db)
		suite.check("write.close", db:close())
		return
	elseif arguments.read then
		local db = assert(sqlite3.open(arguments.read))
		checkContent(db)
		-- The other version must also be able to read what this one adds.
		run(db, "INSERT OR IGNORE INTO words (word) VALUES ('zeta'); DELETE FROM words WHERE word = 'zeta'")
		suite.check("read.close", db:close())
		return
	elseif arguments.writeSaved then
		writeSaved(arguments.writeSaved)
		return
	elseif arguments.readSaved then
		readSaved(arguments.readSaved)
		return
	end
	suite.info("compile options: " .. (function(db)
		local text = rows(db, "PRAGMA compile_options")
		db:close()
		return text
	end)(sqlite3.open_memory()))
	suite.check("version", sqlite3.version())
	local memory = sqlite3.open_memory()
	fill(memory)
	section("content", checkContent, memory)
	section("error", checkErrors, memory)
	section("binding", checkBinding, memory)
	section("decimal.memory", checkDecimals, "decimal.memory", sqlite3.open_memory)
	section("decimal.file", checkDecimals, "decimal.file", sqlite3.open, ROOT .. "/decimals.db")
	-- A file whose name is outside ASCII, closed and opened again.
	local file = ROOT .. "/datos \195\177 \230\151\165.db"
	os.remove(file)
	local db = assert(sqlite3.open(file))
	fill(db)
	suite.check("file.close", db:close())
	db = assert(sqlite3.open(file))
	suite.check("file.rows", rows(db, "SELECT count(*) FROM kinds"))
	db:close()
	local handle = io.open(file, "rb")
	suite.check("file.header", handle and quoted(handle:read(16)))
	if handle then
		handle:close()
	end
	suite.check("file.removed", os.remove(file))
end)
