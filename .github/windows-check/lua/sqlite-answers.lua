-- What a Lua program sees from lsqlite3: one CHECK line per question, through open_memory.
local here = (debug.getinfo(1, "S").source:match("^@(.*[/\\])")) or ""
local case = dofile(here .. "common.lua")
-- Each printed line is one CHECK, numbered in order; the question is part of the value, so an answer cannot move.
local count = 0
local function print( ... )
	local values = {}
	for i = 1, select( "#", ... ) do values[i] = tostring( ( select( i, ... ) ) ) end
	count = count + 1
	case.check( ( "%s%03d" ):format( "q", count ), table.concat( values, " " ) )
end
local s = require( "lsqlite3" )
local db = s.open_memory()
local function show( v )
	if type( v ) == "number" then return string.format( "n:%.17g", v ) end
	return type( v ) == "nil" and "nil" or type( v ):sub( 1, 1 ) .. ":" .. tostring( v )
end
local function ask( sql )
	local out = {}
	local stmt, code = db:prepare( sql )
	if not stmt then print( sql, "=> ERROR " .. tostring( code or db:errcode() ) .. " " .. db:errmsg() ); return end
	while true do
		local r = stmt:step()
		if r == s.ROW then
			local row = {}
			for i = 0, stmt:columns() - 1 do row[#row + 1] = stmt:get_name( i ) .. "=" .. show( stmt:get_value( i ) ) end
			out[#out + 1] = table.concat( row, "," )
		elseif r == s.DONE then break
		else out[#out + 1] = "STEP " .. r .. " " .. db:errmsg(); break end
	end
	stmt:finalize()
	print( sql, "=> " .. table.concat( out, " | " ) )
end
local list = [[
SELECT "not a column"
CREATE TABLE q(a DEFAULT "x", b CHECK(b<>"y"))
INSERT INTO q(b) VALUES("z")
SELECT * FROM q WHERE b="z"
CREATE TABLE parent(id INTEGER PRIMARY KEY, v)
CREATE TABLE child(id INTEGER PRIMARY KEY, p REFERENCES parent(id))
CREATE VIEW vw AS SELECT v FROM parent
CREATE TRIGGER trg AFTER INSERT ON child BEGIN UPDATE parent SET v=1 WHERE id=new.p; END
SELECT rowid FROM vw
ALTER TABLE parent RENAME TO parent_old
SELECT name, sql FROM sqlite_master WHERE name IN ('child','vw','trg') ORDER BY name
SELECT v FROM vw
CREATE TABLE parent(id INTEGER PRIMARY KEY, v, extra)
INSERT INTO parent(id,v) SELECT id,v FROM parent_old
DROP TABLE parent_old
INSERT INTO child VALUES(1,1)
SELECT v FROM vw
SELECT (1.23*2.34) || '', 'v'||(0.1+0.2), CAST(1.23*2.34 AS TEXT)
SELECT (0.1+0.2) || '', quote(0.1+0.2), printf('%s',0.1+0.2), length(0.1+0.2), (0.1+0.2) LIKE '0.3'
SELECT 0.1+0.2
SELECT 47.49 || '', 1e15 || '', 1e100 || '', 1.0 || '', 123456789012345678 || '', 1.0/3 || ''
SELECT CAST('1.8446744073709551e19' AS REAL), CAST('0.1' AS REAL), CAST('9007199254740993' AS REAL)
SELECT round(2.5), round(1.005,2), round(0.285,2), round(1234.5678,-2), round(9007199254740993.0)
SELECT printf('%.2f',2.675), printf('%g',0.1), printf('%.20f',0.1), printf('%!.20g',0.1), printf('%s|%5s|','é','é'), printf('%#x',255), printf('%#6x',255)
SELECT sum(x), avg(x), total(x) FROM (SELECT 1e308 AS x UNION ALL SELECT 1e308)
SELECT sum(x) FROM (SELECT 0.1 AS x UNION ALL SELECT 0.2 UNION ALL SELECT 0.3)
SELECT sum(x) FROM (SELECT 9223372036854775807 AS x UNION ALL SELECT 1)
SELECT group_concat(x) IS NULL, group_concat(x) FROM (SELECT '' AS x)
SELECT date('2026-01-31','+1 month'), datetime('2026-12-30 10:00:00','utc')=datetime('2026-12-30 10:00:00','localtime'), strftime('%s','2026-01-01'), julianday('2026-01-01')
SELECT date('now','subsec') IS NULL, datetime(1700000000,'auto'), datetime(1700000000,'unixepoch'), datetime(1700000000), strftime('%e|%F|%G','2026-01-02')
SELECT date('2026-02-30'), date('2026-13-01'), time('24:00:00'), date('')
SELECT typeof(json('{"a":1}')), json_extract('{"a":1}','$.a')
SELECT iif(1,2,3)
SELECT sqrt(4)
SELECT substring('hello',2,3), substr('hello',0,3), instr('hello','l'), trim('  a '), hex('é'), upper('é'), length('é'), unicode('é'), char(233)
SELECT 'a' LIKE 'A', 'abc' LIKE 'a%', 'a\b' LIKE 'a\\b' ESCAPE '\', 'x' LIKE '%' ESCAPE '%', 10 LIKE '1%'
SELECT 1/0, 5%0, -5%3, 1<<64, ~0, 0x10, '5'+5, '5x'+5, 'x'+5, NULL+1
SELECT 1 IN (SELECT 1), (1) IN ((SELECT 2 UNION SELECT 1))
SELECT CAST('abc' AS INTEGER), CAST(9.99 AS INTEGER), CAST('9223372036854775808' AS INTEGER), CAST(1e30 AS INTEGER), CAST(x'3132' AS TEXT)
CREATE TABLE t(a INTEGER PRIMARY KEY AUTOINCREMENT, b TEXT UNIQUE NOT NULL, c REAL DEFAULT 1.5, CHECK(length(b)>1))
INSERT INTO t(b) VALUES('aa'),('bb')
INSERT INTO t(b) VALUES('aa')
INSERT INTO t(b) VALUES(NULL)
INSERT INTO t(b) VALUES('c')
INSERT OR REPLACE INTO t(b) VALUES('aa')
SELECT a,b,c FROM t ORDER BY a
SELECT a,b FROM t
SELECT DISTINCT b FROM t
SELECT b, count(*) FROM t GROUP BY b
SELECT b FROM t UNION SELECT 'zz' UNION SELECT 'ab'
SELECT nocol FROM t
SELECT * FROM notable
SELEC 1
SELECT 1 +
SELECT nofunc(1)
SELECT count(1,2,3)
SELECT * FROM t WHERE
INSERT INTO t VALUES(1)
CREATE TABLE t(a)
CREATE TABLE IF NOT EXISTS t(a)
DROP TABLE nope
CREATE TABLE bad(a, a)
CREATE TABLE lazy(a, CHECK(nocol>1))
CREATE TABLE returning(filter, over, window, do, nothing, generated, always, materialized, first, last, nulls, within)
SELECT first FROM returning
SELECT max(a) first FROM t
SELECT a returning FROM t
SELECT a AS window, 1 filter, 2 over FROM t
SELECT a FROM t WHERE rowid=1 HAVING 1
SELECT max(a) FROM t HAVING 1
SELECT cast(a as text) k FROM t ORDER BY k COLLATE NOCASE DESC LIMIT 1 OFFSET 1
SELECT * FROM t AS x JOIN t AS y USING(a) WHERE a=2
SELECT x.a, y.a FROM t x LEFT JOIN t y ON y.a=x.a+1 ORDER BY 1
CREATE INDEX ti ON t(c)
CREATE INDEX ti ON t(c)
PRAGMA foreign_keys
PRAGMA journal_mode
PRAGMA synchronous
PRAGMA encoding
PRAGMA page_size
PRAGMA cache_size
PRAGMA auto_vacuum
PRAGMA user_version=5
PRAGMA user_version
PRAGMA schema_version
PRAGMA table_info(t)
PRAGMA index_list(t)
PRAGMA foreign_key_list(child)
PRAGMA integrity_check
PRAGMA quick_check
PRAGMA case_sensitive_like=1
SELECT 'a' LIKE 'A'
PRAGMA legacy_file_format
PRAGMA writable_schema=1
UPDATE sqlite_master SET sql=sql WHERE name='t'
PRAGMA writable_schema=0
BEGIN
SAVEPOINT s
INSERT INTO t(b) VALUES('dd')
ROLLBACK TO s
COMMIT
COMMIT
ROLLBACK
SELECT count(*) FROM t
SELECT last_insert_rowid(), changes(), total_changes()>0
ATTACH ':memory:' AS aux1
CREATE TABLE aux1.z(a)
DETACH aux1
DETACH aux1
VACUUM
REINDEX
ANALYZE
EXPLAIN QUERY PLAN SELECT * FROM t WHERE b='aa'
WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x<5) SELECT group_concat(x) FROM c
SELECT zeroblob(3)=x'000000', quote(x'0102'), quote(1.5), quote('a''b'), quote(0.1), quote(NULL)
SELECT ?1000
SELECT 1 -- comment
SELECT 1 /* comment
SELECT 1;;
SELECT 01, 1_000
SELECT 'a' 'b'
SELECT x'0'
SELECT load_extension('x')
SELECT randomblob(0) IS NULL, typeof(random()), nullif(1,1), coalesce(NULL,2), ifnull(NULL,3), likely(1), abs(-2)
SELECT min(1,2), max('a','b'), min(NULL,1), abs('x'), replace('aaa','a','b'), soundex('x')
]]
for line in list:gmatch( "[^\n]+" ) do ask( line ) end
print( "changes", db:changes(), db:total_changes() > 0, db:isopen() )
for a in db:nrows( "SELECT a,b FROM t ORDER BY a" ) do print( "nrows", a.a, a.b ) end
db:create_function( "nofunc", 1, function( ctx, v ) ctx:result( ( v or 0 ) + 1 ) end )
ask( "SELECT nofunc(41)" )
db:create_function( "iif", 3, function( ctx ) ctx:result( "mine" ) end )
ask( "SELECT iif(1,2,3)" )
db:create_function( "json", 1, function( ctx ) ctx:result( "mine" ) end )
ask( "SELECT json('x')" )
print( "exec", db:exec( "SELECT 1; SELEC 2" ), db:errmsg() )
print( "close", db:close() )
-- Everyday queries whose answer differs between 3.19.0 and 3.55.0, each next to a way of asking that gives the same in
-- both. The questions with 'now' count on the time zone that windows-check.py gives this case: five hours behind UTC.
db = s.open_memory()
list = [[
CREATE TABLE player(id INTEGER PRIMARY KEY, name TEXT, team INTEGER, points INTEGER)
INSERT INTO player VALUES(1,'Ana',1,5),(2,'Bob',2,9),(3,'Cai',1,7),(4,'Dan',2,1)
SELECT name, count(*) FROM player GROUP BY team
SELECT name FROM player GROUP BY team
SELECT min(name), count(*) FROM player GROUP BY team
SELECT name, max(points) FROM player GROUP BY team
CREATE VIEW names AS SELECT id, name FROM player
SELECT names.id FROM names WHERE names.id=1
SELECT p.id FROM (SELECT id FROM player) p WHERE p.id=1
SELECT names.id AS id FROM names WHERE names.id=1
SELECT p.id FROM player p WHERE p.id=1
CREATE TABLE level(id INTEGER PRIMARY KEY, open BOOLEAN DEFAULT true, done BOOLEAN DEFAULT false, kept BOOLEAN DEFAULT 'true')
INSERT INTO level(id) VALUES(1)
SELECT open, done FROM level
SELECT count(*) FROM level WHERE open='true'
SELECT kept FROM level
CREATE TABLE item(id INTEGER PRIMARY KEY, player INTEGER, qty INTEGER)
INSERT INTO item VALUES(1,4,9),(2,1,9),(3,3,9),(4,2,1)
SELECT player.name FROM player LEFT JOIN item ON item.player=player.id WHERE item.qty>4
SELECT player.name FROM player LEFT JOIN item ON item.player=player.id WHERE item.qty>4 ORDER BY player.id
SELECT printf('%.2f',0.285)
CREATE TABLE bag(returning)
CREATE TABLE sack(nothing)
CREATE TABLE quoted("returning", "nothing")
CREATE TABLE visit(day TEXT, CHECK(day<=date('now')))
INSERT INTO visit VALUES('2020-01-01')
CREATE TABLE trip(day TEXT, CONSTRAINT past CHECK(day<=CURRENT_DATE))
INSERT INTO trip VALUES('2020-01-01')
INSERT INTO trip VALUES('9999-12-31')
SELECT day FROM trip
SELECT item.id, names.id FROM item JOIN names ON names.id=item.player WHERE item.id=1
SELECT item.id AS item, names.id AS player FROM item JOIN names ON names.id=item.player WHERE item.id=1
SELECT 2 IN ((SELECT id FROM player)), 2 IN (SELECT id FROM player)
SELECT datetime('now','utc')=datetime('now'), datetime('now','utc')=datetime('now','+5 hours')
SELECT datetime('now','localtime','localtime')=datetime('now','-5 hours'), datetime('now','localtime','localtime')=datetime('now','-10 hours')
SELECT datetime('now','localtime')=datetime('now','-5 hours')
SELECT NOT 0.5, 0.5 AND 1, 0.5 OR 0
SELECT NOT 0.5<>0, 0.5<>0 AND 1, 0.5<>0 OR 0
CREATE TABLE typed(a integer, b varchar(10))
PRAGMA table_info(typed)
CREATE TABLE score(id INTEGER PRIMARY KEY, points INTEGER)
INSERT INTO score VALUES(1,5)
ALTER TABLE score ADD COLUMN level INTEGER DEFAULT 0 CHECK(level>0)
ALTER TABLE score ADD COLUMN stars INTEGER DEFAULT 1 CHECK(stars>0)
SELECT best.name AS name FROM (SELECT id, name, points FROM player ORDER BY points DESC) best JOIN item ON item.player=best.id
SELECT best.name AS name FROM (SELECT id, name, points FROM player ORDER BY points DESC) best JOIN item ON item.player=best.id ORDER BY best.points DESC
]]
for line in list:gmatch( "[^\n]+" ) do ask( line ) end
db:close()
case.done()
