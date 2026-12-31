-- Opens or creates a database file, adds a row, prints everything and the integrity check: twice for each journal
-- mode, so the second time reads what the first one wrote.
local here = (debug.getinfo(1, "S").source:match("^@(.*[/\\])")) or ""
local case = dofile(here .. "common.lua")
-- Each printed line is one CHECK, numbered in order; the question is part of the value, so an answer cannot move.
local count = 0
local function print( ... )
	local values = {}
	for i = 1, select( "#", ... ) do values[i] = tostring( ( select( i, ... ) ) ) end
	count = count + 1
	case.check( ( "%s%03d" ):format( "f", count ), table.concat( values, " " ) )
end
local s = require( "lsqlite3" )
local root = case.workFolder( ... )
for _, mode in ipairs { "delete", "wal" } do
for _ = 1, 2 do
local d = s.open( root .. "/" .. mode .. ".db" )
print( s.version() )
d:exec( "PRAGMA journal_mode=" .. mode )
print( d:exec( "CREATE TABLE IF NOT EXISTS t(a INTEGER PRIMARY KEY,b,c REAL); CREATE INDEX IF NOT EXISTS i ON t(b DESC); INSERT INTO t(b,c) VALUES('" .. s.version() .. "',0.1+0.2)" ) )
for a, b, c in d:urows( "SELECT a,b,c FROM t" ) do print( a, b, string.format( "%.17g", c ) ) end
for r in d:urows( "PRAGMA integrity_check" ) do print( r ) end
print( d:close() )
end
end
case.done()
