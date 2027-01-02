# SQLite 3.55.0

`sqlite3.c`, `sqlite3.h` and `sqlite3ext.h` come unchanged from SQLite's amalgamation:

- address: https://www.sqlite.org/2026/sqlite-amalgamation-3550000.zip
- size of the zip: 3,076,745 bytes
- SHA3-256 of the zip: `d1ae05ff834bde94ce8d795034d3727ea12fae09711b96703539ba580b824214`
- SHA3-256 of `sqlite3.c`: `0ec0baba5c3f7d2a1b50193495f90d4336bf218d7d10ee29af0c7dedf16d3156`, as sqlite.org lists it for 3.55.0

Windows compiles this folder. Android and Linux compile `external/sqlite3` (3.19.0) for now; macOS, iOS and tvOS link
the system's own `libsqlite3`.

## What keeps today's answers

- Decimals written as text keep 15 significant digits, as 3.19.0 wrote them (3.55.0 writes 17 by default:
  `1.23*2.34` is `2.8782` and not `2.8781999999999997`). Right after each successful open the engine calls
  `sqlite3_test_control(36, <connection>, 15, (int *)0)`; 36 is `SQLITE_TESTCTRL_FP_DIGITS`. The call is made in
  the two places that open a database on Windows:
  - `external/lsqlite3-7/lsqlite3.c`, `lsqlite_do_open` (used by `open` and `open_memory`), under `_WIN32`;
  - `platform/windows/Corona.Native.Library.Win32/Interop/Storage/SQLiteStoredPreferences.cpp`,
    `DatabaseConnection::Open`.

  The call is by number because `lsqlite3.c` includes the older header of its own folder, which does not name it.
  `SQLITE_UNTESTABLE` must never be defined, or the call does nothing.
- Two build options, in `platform/windows/SQLite.Library/SQLite.Library.Win32.Internals.props`:
  - `SQLITE_DEFAULT_LEGACY_ALTER_TABLE`: renaming a table works as in 3.19.0;
  - `SQLITE_ALLOW_ROWID_IN_VIEW`: `rowid` of a view gives NULL, not an error.

A platform that moves to this folder has to repeat the call at each place it opens a database, and both options.

## Answers that differ from 3.19.0

Found by the 179 questions of `.github/windows-check/lua/sqlite-answers.lua`, by the other SQLite cases of the
Windows check, and by comparing both versions on a Mac with more queries; SQLite's own list of changes covers the rest.

In everyday queries and saved databases. The check asks for an example of each: the last 46 questions of
`sqlite-answers.lua` and, for files that 3.19.0 wrote, `readSaved` in `sqlite.lua`.

- A column next to `count`, `sum` or `avg`, or chosen by `GROUP BY` alone, comes from the first row of the group (was
  the last): `SELECT name, count(*) FROM player GROUP BY team`. SQLite promises neither; with one `max` or `min` it is
  still the row that holds it. `min(name)` gives the same in both versions.
- A column asked for with a table's name, in a query that reads a view or a subquery, loses that name:
  `SELECT v.id FROM v` names it `id` (was `v.id`), so Lua reads `row.id` and no longer `row["v.id"]`.
  `SELECT v.id AS id` gives `id` in both. In a join this is so for every table, so two columns can get the same name:
  `SELECT item.id, v.id FROM item JOIN v ON v.id=item.player` names both `id` (were `item.id` and `v.id`), and a row
  from `nrows` keeps only the last one. There each column needs an alias of its own, which gives the same names in
  both: `SELECT item.id AS item, v.id AS player`. A join of tables alone named both `id` in 3.19.0 too.
- `DEFAULT true` and `DEFAULT false` mean 1 and 0 (were the texts `'true'` and `'false'`). Rows written before keep
  their text and new ones hold the number, but in a column that `ALTER TABLE` added, the rows older than the column
  read as the number too. `DEFAULT 'true'` keeps the text. When 3.19.0 made an index on a column added that way, run
  `REINDEX` before changing that column in the older rows or deleting them: until then both fail with "database disk
  image is malformed", and a query that uses the index still finds those rows as `'true'`.
- `returning` and `nothing` are keywords: as a name they need quotes. A database with a table, column, index, view or
  trigger that has one of them without quotes, or an alias inside a view or a trigger, cannot be read at all: each
  query on its tables fails with "malformed database schema". After `PRAGMA writable_schema=ON` the name can get its
  quotes in the `sql` column of `sqlite_master`, in every row that has it; the file is then read as before, once it is
  opened again.
- Rows may come in another order where a query has no `ORDER BY`, for example a `LEFT JOIN` with a condition on the
  second table.
- An `ORDER BY` inside a subquery that is joined may no longer order the result:
  `SELECT best.name FROM (SELECT id, name FROM player ORDER BY points DESC) best JOIN item ON item.player=best.id`
  gave the names by points. SQLite never promised it. Write the `ORDER BY` at the end of the whole query, and ask for
  the column it needs inside the subquery.
- `datetime('now','utc')` gives the time in UTC, as `datetime('now')` does in both versions. 3.19.0 moved it by the
  time zone once more: in New York in winter, at 12:00 UTC, it gave 17:00. `date`, `time`, `julianday` and `strftime`
  did the same; on a device set to UTC nothing changes. Write `datetime('now')`. Times an app saved with `'now','utc'`
  are wrong by the time zone the device had then, summer time included, and do not match the new ones. Nothing corrects
  them, and the file does not say which time zone it was: the app has to decide whether to correct them, mark them or
  leave them. `datetime('now','utc','localtime')` gives the local time (was the time in UTC);
  `datetime('now','localtime')` gives it in both versions.
- `ALTER TABLE ... ADD COLUMN` with a `CHECK` checks the whole table. It fails with "CHECK constraint failed", and the
  column is not added, when a saved row breaks the new `CHECK` or one the table already had:
  `ADD COLUMN level INTEGER DEFAULT 0 CHECK (level > 0)` in a table with rows. 3.19.0 added it, with rows that broke
  their own `CHECK`; in such a table every later column with a `CHECK` is refused until those rows are corrected. In a
  table with rows and a `CHECK` on `date('now')` it fails with "SQL logic error". An app that changes its tables this
  way stops there, or finds no such column later: give a `DEFAULT` that the new `CHECK` accepts, and first correct the
  rows that break an older `CHECK`, or a new one that looks at other columns.
- `PRAGMA table_info` gives the types `ANY`, `BLOB`, `INT`, `INTEGER`, `REAL` and `TEXT` in capitals, also when the
  table was made with `integer`. Other types, `varchar(10)` for one, stay as they were written. Turn the text into
  capitals before comparing it.
- `round(0.285,2)` gives 0.28 (was 0.29), and `printf('%.2f',0.285)` too. An index on such an expression that 3.19.0
  wrote can miss rows, until `REINDEX`. So can an index on a number turned into text or on `quote()`.
- A `CHECK` that uses `date('now')` refuses every row: each `INSERT`, and each `UPDATE` of a column it names, fails
  with "non-deterministic use of date() in a CHECK constraint", in new tables and in saved ones. `time`, `datetime`,
  `julianday` and `strftime` do the same, with `'now'`, `'localtime'`, `'utc'` or no date. The saved rows can be read,
  but `PRAGMA integrity_check` fails with the same error. `CURRENT_DATE`, `CURRENT_TIME` and `CURRENT_TIMESTAMP` in a
  `CHECK` work in both versions: for a saved table, copy the rows into a new one that has them.

Others:

- Results SQLite corrected: `date('2026-02-30')` gives `2026-03-02` and `time('24:00:00')` gives `00:00:00`; long sums
  are more exact (`0.1+0.2+0.3` summed is `0.59999999999999998`, was `0.60000000000000009`);
  `CAST('1.8446744073709551e19' AS REAL)` is `1.8446744073709552e+19`.
- `x IN ((SELECT ...))`, with double brackets, looks in every row of the query (was only the first). One pair of
  brackets looks in every row in both versions; for the first row write `x = (SELECT ... LIMIT 1)`.
- `'localtime'` written twice moves the time once (was twice): `datetime('now','localtime','localtime')`. Write it once.
- A number between -1 and 1 that is not 0 counts as true in `NOT`, `AND` and `OR`: `NOT 0.5` is 0, `0.5 AND 1` and
  `0.5 OR 0` are 1 (were 1, 0 and 0). `WHERE 0.5` was true already. `0.5 <> 0` in its place gives the same in both.
- Some error texts have other words: `file is not a database` (was `file is encrypted or is not a database`),
  `incomplete input` (was `near "…": syntax error`), `HAVING clause on a non-aggregate query`, and a failed CHECK
  names its expression.
- A `CHECK` sees the value after it is converted to the column's type: `CHECK (typeof(a) = 'integer')` on an `INTEGER`
  column accepts the text `'5'` (was refused).
- A number of 15 digits or more, turned into text, may differ in the last digit.
- `quote(0.1+0.2)` writes `0.30000000000000004` (was `3.00000000000000044408e-01`), the same number.
- A decimal written inside a query is read exactly: `-1.25e300` in a query now equals the same number stored from Lua.
- `'x' LIKE '%' ESCAPE '%'` is 0 (was 1).
- `PRAGMA legacy_file_format` is ignored: new databases get format 4, and reading it gives no row.
- `EXPLAIN QUERY PLAN` has the columns `id`, `parent`, `notused`, `detail` (was `selectid`, `order`, `from`,
  `detail`).
- A column without a name of its own keeps a comment that follows it: `SELECT 1 -- comment` names it
  `1 -- comment`.
- `printf('%!.20g',0.1)` writes `0.1000000000000000056` (was `0.1`).
- What was an error now works: `json`, `iif`, `substring` and other newer functions, `HAVING` without `GROUP BY` on
  an aggregate, `?1000`, `1_000`, the `auto` and `subsec` date modifiers.

`.github/windows-check/golden/sqlite*.changed-since-release.txt` name each answer that differs from the release.
The two answers about `'now'` that changed show it only in a time zone that is not UTC, and GitHub's machines run on
UTC, so the check gives `sqlite-answers.lua` one that is five hours behind it.
