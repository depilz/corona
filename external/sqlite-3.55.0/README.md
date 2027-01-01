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

Found by the 133 questions of `.github/windows-check/lua/sqlite-answers.lua` and the other SQLite cases of the
Windows check; SQLite's own list of changes covers the rest.

- Results SQLite corrected: `round(0.285,2)` gives 0.28 (was 0.29); `date('2026-02-30')` gives `2026-03-02` and
  `time('24:00:00')` gives `00:00:00`; long sums are more exact (`0.1+0.2+0.3` summed is `0.59999999999999998`, was
  `0.60000000000000009`); `CAST('1.8446744073709551e19' AS REAL)` is `1.8446744073709552e+19`.
- `returning` is a keyword: as a table or column name it needs quotes.
- Some error texts have other words: `file is not a database` (was `file is encrypted or is not a database`),
  `incomplete input` (was `near "…": syntax error`), `HAVING clause on a non-aggregate query`, and a failed CHECK
  names its expression.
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
