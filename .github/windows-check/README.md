# Windows check

`.github/workflows/windows-check.yml` builds the Windows app template, the Simulator and CoronaBuilder on a GitHub
Windows runner with no secret, then uses what it built:

1. `windows-check.py build-host` links three small test programs (`host/`) with the libraries the solutions left.
2. `windows-check.py libraries` checks digests, markdown, LuaFileSystem, LuaSocket and SQLite in every built program
   and in the programs of the last public release (3740), against the answers in `golden/`. Each program also reads
   the databases every other one wrote: the programs of the build must read the same, and the release's may differ
   from them only in the names of `golden/sqlite.changed-since-release.txt`. The release also writes the files that
   the new SQLite reads in another way (`golden/sqlite-saved.txt`), and each program reads its own copy: two that
   cannot be read until a name in them gets quotes, one that has those quotes already, one with a column added with
   `DEFAULT true`, one with an index on such a column, whose rows cannot be changed until `REINDEX`, one with an index
   on `round()` that misses a row until `REINDEX`, and one with a `CHECK` on `date('now')`, which can be read and
   takes no new row. `sqlite-answers` runs in a fixed time zone, five hours behind UTC (`CASE_ENV` in the script):
   GitHub's machines run on UTC, where two answers about dates that changed look the same. The digests run once more
   with Windows' FIPS policy on (`--fips`, which only the workflow passes): the script sets the policy, asks Windows
   in a new process whether it is on, and puts back what the registry held, no value included; when Windows says it is
   off the line is UNTESTED. The built DLL, Simulator and CoronaBuilder must name `bcrypt.dll` and hold no "CryptoPP";
   the release's DLL must hold it, or the search proves nothing and is UNTESTED. Last, the build's `LuaToCppFile.bat`
   must compile a good Lua file and refuse a broken one.
   `lua/live-manifest.lua` loads the Android packager's `create_build_properties.lua` and compares the two text files of
   a Live Build, the list of files and the exclude list, for a small project it makes.
3. `windows-check.py assemble` lays the build over the release into one SDK folder. The release's files of Apache Ant
   are left out, or they would hide a build that still needs them, and the step fails if the build brings one.
4. `windows-check.py pack` packs `.github/smoke-build/project` for Win32, the web and Android with that SDK's
   CoronaBuilder. "The Android pack" below says what it compares and plants.
5. `windows-check.py simulator` tries to start the Simulator with Mesa's software OpenGL. It is a try: it cannot fail
   the job, and the step "NOT TESTED - the Simulator did not start here" shows when it did not run. When the Simulator
   warns about the video hardware, the try answers "Ignore" as a user can, and it names the OpenGL files that were
   loaded. The project covers the screen with one colour and reads a pixel back; only the right colour counts.
   Before that, it asks the Simulator's own copies of the libraries: the digests of one text, an SQLite file written
   and read again, and a preference read again from its file; the script also checks the name of the sandbox folder.
   One line says whether they were right, wrong or not asked. A wrong answer is a warning and does not fail the job.

## How to run it

- **On GitHub:** it runs by itself on every push to a pull request that touches one of the `paths` of the workflow.
- **On any machine with Python 3**, no Windows needed:

  ```
  python3 .github/scripts/windows-build.py selftest
  python3 .github/windows-check/windows-check.py selftest
  python3 .github/scripts/windows-files.py .
  ```

  The last one needs the submodules the workflow names in `SUBMODULES`.
- **On a Windows machine** with Visual Studio 2022, the v142 tools and their MFC: run the `run:` lines of the
  workflow's build job in their order, from the root of the repository.

`python3 .github/windows-check/windows-check.py --help` lists every mode and its options.

## Words and exit codes

Each line is `windows-check: <word>: <name>: <detail>`.

| Word | Meaning |
|---|---|
| ok | passed |
| FAIL | failed |
| RECORDED | there was no answer to compare with; allowed only with `--record` |
| KNOWN | fails, and `golden/<case>.known-failure.txt` says why; the end of its output is printed, so read there that it still fails for that reason; if it passes, the run fails until that file goes, or records its answers with `--record` |
| PINS NEEDED | Gradle fetched files that are not in the list of Android downloads; allowed only with `--record` |
| UNTESTED | could not run here |

RECORDED, KNOWN, PINS NEEDED and UNTESTED never count as passed. Exit 0: every check passed; 1: a check failed, or
was RECORDED or PINS NEEDED without `--record`; 2: cannot check; 3: the Simulator did not run a project.

## Recording answers

A case with no file in `golden/` is RECORDED: nothing says what is right, so the check fails. Its answers are still
printed into the job log, between two lines that carry the file's name, line count and SHA-256. Save the job's log,
then:

```
python3 .github/windows-check/windows-check.py from-log <saved log>
```

writes those files into `golden/`, and writes none if one of them does not match its first line. Read them, then commit
them. No step of the workflow uses `--record`. The option lets a run with a missing answer pass, for a run by hand; an
answer that differs from a committed file fails with it too.

To replace answers that are meant to change, delete their file in `golden/`: the next run fails and prints the new ones.

GitHub puts asterisks in its log in place of what looks like a password, so a line with such a text is printed as
`hex` and its bytes in hexadecimal. `from-log` turns it back.

## The Android pack

Before Gradle, the packager unpacks `android-template.zip` with `7za.exe`, copies the libraries of `lib/gradle` into it
and makes `input.zip`. The check sets the preference `retainBuildTmpDir`, so that the packager leaves its folder, and
compares it with the SDK folder: every file of the template and every library must be there and in `input.zip`, byte for
byte. Two files are only looked for in the folder, because Gradle writes the app's own over them: `AndroidManifest.xml`
and `strings.xml`. In `input.zip`, made before Gradle, they are compared too. The log must show one command that
unpacks, one that zips, one Gradle and no Ant.

The list of the APK (name, size and SHA-256 of each file) is printed between two `windows-check: apk` lines, so that two
runs can be compared by their logs. `from-log` leaves it alone.

Each run then damages the SDK folder in three ways: one byte of the template changed, no template, no `lib/gradle`. Each
pack must end with an error that names the path, with no APK and before Gradle. The two refusals of the next section
follow. Last, a pack reaches the SDK through a linked folder whose name has a space, `&`, an accent and a Greek letter.
Only the folder it leaves is judged. How Gradle copes with such a path is printed, and it is stopped after 3 minutes.

## Android downloads

`android/verification-metadata.xml` is Gradle's dependency verification file: the SHA-256 of every file the Android
pack may download. `assemble` adds it to the SDK folder's copy of `android-template.zip`, as
`gradle/verification-metadata.xml`, with the sum of Gradle's own distribution in the wrapper's properties. The
template that developers get does not change. The pack gives Gradle a new, empty home folder, so nothing already on
the machine is used unchecked.

Gradle refuses any file that is not in the list or differs from it, at every run. The pack then hashes what Gradle
fetched: a listed file that differs is a FAIL, and the files outside the list are printed between two
`windows-check: pins` lines and are PINS NEEDED, which fails the job. Gradle stops at the first files it refuses, so
files it asks for after them show only in a later run. Each run also plants two refusals: the pack with one wrong sum in
the list, which must stop and name that file, and the wrapper given a small local zip with a wrong sum, which it must
refuse. The first one packs with the preference `debugBuildProcess` at 1, where the packager hides the output of
`7za.exe`, as it does by default. The other Android packs use 2.

**The list moves with Android's build tool.** Whoever changes the template's Gradle, its Android Gradle plugin or a
library it fetches changes the list in the same pull request, together with `GRADLE_ZIP` and `GRADLE_SHA256` in
`windows-check.py` when the distribution changes. Without that the Android pack fails and names the files. New sums go
in a commit of their own that says where they come from.

## Files

| Folder | What |
|---|---|
| `host/` | the three test programs and `build.cmd`, which builds them with the workflow's toolset and SDK versions |
| `lua/` | the Lua cases and the runner they share |
| `vectors/crypto.txt` | the digest cases; `make-crypto-cases.py` writes and checks them |
| `markdown/` | the markdown texts; `golden/markdown.json` holds what they render to |
| `golden/` | the recorded answers, the known failures, and per case the names that changed since the release |
| `android/` | the list of Android downloads |

`.gitattributes` turns off line-end conversion for this whole folder: the files keep their exact bytes.
