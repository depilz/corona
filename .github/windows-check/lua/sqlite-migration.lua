-- The usual "rename, create, copy, drop" upgrade of a table that another one, a view and a trigger refer to, with and
-- without legacy_alter_table.
local here = (debug.getinfo(1, "S").source:match("^@(.*[/\\])")) or ""
local case = dofile(here .. "common.lua")
-- Each printed line is one CHECK, numbered in order; the question is part of the value, so an answer cannot move.
local count = 0
local function print( ... )
	local values = {}
	for i = 1, select( "#", ... ) do values[i] = tostring( ( select( i, ... ) ) ) end
	count = count + 1
	case.check( ( "%s%03d" ):format( "m", count ), table.concat( values, " " ) )
end
local s = require( "lsqlite3" )
for _, legacy in ipairs { "off", "on" } do
for _, fk in ipairs { 0, 1 } do
	local db = s.open_memory()
	if legacy == "on" then db:exec( "PRAGMA legacy_alter_table=ON" ) end
	db:exec( "PRAGMA foreign_keys=" .. fk )
	for sql in ( [[CREATE TABLE parent(id INTEGER PRIMARY KEY, v);CREATE TABLE child(id INTEGER PRIMARY KEY, p REFERENCES parent(id));CREATE VIEW vw AS SELECT v FROM parent;INSERT INTO parent VALUES(1,'a');INSERT INTO child VALUES(1,1);ALTER TABLE parent RENAME TO parent_old;CREATE TABLE parent(id INTEGER PRIMARY KEY, v, extra);INSERT INTO parent(id,v) SELECT id,v FROM parent_old;DROP TABLE parent_old;INSERT INTO child VALUES(2,1);SELECT v FROM vw;ALTER TABLE child ADD COLUMN x]] ):gmatch( "[^;]+" ) do
		local r = db:exec( sql )
		if r ~= 0 then print( "legacy=" .. legacy, "fk=" .. fk, r, db:errmsg(), sql ) end
	end
	for r in db:urows( "SELECT sql FROM sqlite_master WHERE name='child'" ) do print( "legacy=" .. legacy, "fk=" .. fk, r ) end
end
end
case.done()
