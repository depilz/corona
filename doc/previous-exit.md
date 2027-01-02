# How the app ended the last time

When the system closes an app, or the app crashes, the app cannot say so at that moment. On Android 11 and newer, the
system keeps a record of how each of the app's processes ended, and two `system.getInfo` keys read it after the next
start:

- `system.getInfo( "previousExit" )` returns a table that says how the app ended.
- `system.getInfo( "previousExitTrace" )` returns the trace that Android kept of that ending, or `nil`.

The engine reads the record only when the app asks, and asks Android again on each call.

iPhone and iPad have no such record. They give an app reports about its past days instead, and the `exitReport` event
brings them to an app that listens for it.

## Example

```lua
local exit = system.getInfo( "previousExit" )

if exit == nil then
    print( "This engine does not have the key" )
elseif exit.status == "available" then
    -- The same record comes back on every start until the app ends again, so remember the last one seen.
    local time = tostring( exit.time )
    if time ~= system.getPreference( "app", "lastExitTime" ) then
        system.setPreferences( "app", { lastExitTime = time } )
        print( "The app ended: " .. exit.reason, exit.engineTag )
    end
else
    print( "Nothing to read: " .. exit.status )
end
```

## previousExit

An engine with this key always returns a table. An older engine returns `nil`, so test for `nil` first and then look at
`status`:

| `status` | Meaning |
|---|---|
| `"available"` | Android has a record. The fields below are in the table. |
| `"none"` | Android 11 or newer has no record of the app: a first start, or the record was lost. |
| `"failed"` | Android 11 or newer has the records, but reading them failed. The log says why. |
| `"unsupported"` | The platform cannot answer: Android 10 and older, iPhone, iPad, Apple TV, macOS, Windows, Linux, HTML5 and the Simulator. |

Only `"available"` comes with other fields:

| Field | Value |
|---|---|
| `reason` | Why the process ended, one of the words below. |
| `code` | Android's own number for the reason. |
| `exitStatus` | The exit code when the app ended itself, or the number of the signal that ended it. 0 for any other ending, and when Android did not get the number, which was seen once after a native crash on Android 13. |
| `time` | When it ended, in whole seconds, as `os.time()` gives them. |
| `importance` | What the process was to the system shortly before: `"foreground"`, `"foregroundService"`, `"visible"`, `"perceptible"`, `"service"`, `"topSleeping"`, `"cantSaveState"`, `"cached"`, `"gone"` or `"unknown"`. |
| `description` | Android's own text about the ending. Absent when Android gives none. Its wording can change between versions. |
| `pss`, `rss` | The memory the process used, in kB, when Android last measured it. Absent when Android never did, which is common after a short run. It can be far from what the app really used at the end. |
| `engineTag` | Set when the engine ended the app, or was about to: `"luaError"` or `"stuckSuspend"`. Absent otherwise. |

The reasons:

| `reason` | `code` | What happened |
|---|---|---|
| `"unknown"` | 0 | Android does not know. A reason newer than this engine also reads `"unknown"`, with its own `code`. |
| `"exitSelf"` | 1 | The app ended its process itself, with `os.exit()` for example. |
| `"signaled"` | 2 | A signal ended it. An end with the memory full can read this way, with `exitStatus` 9, also on a device that reports others as `"lowMemory"`. |
| `"lowMemory"` | 3 | The system needed the memory. |
| `"crash"` | 4 | An error in Java code that nothing caught. |
| `"crashNative"` | 5 | A crash in native code. |
| `"anr"` | 6 | The app did not respond. |
| `"initializationFailure"` | 7 | The process did not start properly. |
| `"permissionChange"` | 8 | A permission of the app changed. |
| `"excessiveResourceUsage"` | 9 | The app used too much of the device. |
| `"userRequested"` | 10 | The app was stopped on request: by the user, from the system's settings for example, or by a tool or a part of the system. |
| `"userStopped"` | 11 | The device user that the app ran under was stopped. |
| `"dependencyDied"` | 12 | Something the process depended on ended. |
| `"other"` | 13 | Another reason of the system. |
| `"freezer"` | 14 | The system had frozen the app in the background and then ended it. |
| `"packageStateChange"` | 15 | The app, or a part of it, was disabled or changed. |
| `"packageUpdated"` | 16 | The app was updated. |

A Lua error and a pause that never ends both read as `"crash"`, like any other. `engineTag` tells them apart:

- `"luaError"`: a Lua error that the app did not handle. The engine marks it before it shows the error, so if the system
  ends the app while the message is on the screen, `reason` is the system's and `engineTag` is still `"luaError"`.
- `"stuckSuspend"`: the user came back to the app, and the work of its last pause never ended.

## previousExitTrace

A string with the trace's bytes as Android gives them, cut at 1 MB (1,048,576 bytes). It is `nil` when there is none,
when it cannot be read, and on every platform where `status` is `"unsupported"`.

- After the app did not respond: text, with what each thread was doing. Sometimes Android keeps none.
- After a crash in native code: a binary file, a "tombstone" in protocol buffer format, on Android 12 and newer.
- After an error in Java code: none.

The trace can be there with another reason. An app that stopped responding, recovered and was closed by the user later
reads `"userRequested"` and still has the trace of the earlier moment.

## "none" and "unsupported" are different answers

`"none"` means that the system keeps records and has none of this app. `"unsupported"` means that the system does not
tell apps.

iPhone and iPad answer `"unsupported"` because iOS does not tell an app how its last run ended. What it does tell comes
with the `exitReport` event.

## exitReport

On iPhone and iPad, Apple's MetricKit gives an app reports about its own past runs: how many times it ended and why, and
its crashes and hangs. The engine sends each of them to `Runtime` as an `exitReport` event:

```lua
local function onExitReport( event )
    if event.kind == "exits" and event.foreground then
        print( "Ended for memory on screen: " .. event.foreground.memoryLimit )
    elseif event.kind == "crash" then
        print( "Crashed, version " .. tostring( event.appVersion ), event.signal )
    elseif event.kind == "hang" then
        print( "Did not respond for " .. tostring( event.duration ) .. " seconds" )
    end
end

Runtime:addEventListener( "exitReport", onExitReport )
```

On other platforms the listener is never called, and `Runtime:hasEventSource( "exitReport" )` is `false`.

| `kind` | One event for each |
|---|---|
| `"exits"` | Report of how many times the app ended, by reason. |
| `"crash"` | Crash. |
| `"hang"` | Time that the app did not respond to the user. |

A field that Apple does not give is absent:

| Field | `kind` | Value |
|---|---|---|
| `name` | all | `"exitReport"` |
| `kind` | all | One of the three words above. |
| `from`, `to` | all | The period that Apple's report covers, in whole seconds, as `os.time()` gives them. |
| `appVersion` | all | The version of the app that the report is about. For `"exits"`, the newest one of the period. |
| `foreground`, `background` | `"exits"` | Two tables of counts: the times the app ended on the screen, and off the screen. |
| `signal` | `"crash"` | The number of the signal. |
| `exceptionType`, `exceptionCode` | `"crash"` | The numbers of the system's (Mach) exception. A very large code loses its last digits, as any number in Lua. |
| `terminationReason` | `"crash"` | Apple's own text about the ending. |
| `duration` | `"hang"` | How long it lasted, in seconds. |

The counts:

| Count | In | The app |
|---|---|---|
| `normal` | both | Ended normally, or the system closed it in good order. |
| `memoryLimit` | both | Used more memory than the system allows an app. |
| `badAccess` | both | Used memory that it may not use. |
| `abnormal` | both | Ended abnormally, with `abort()` or an error that nothing caught for example. |
| `illegalInstruction` | both | Ran an instruction that does not exist. |
| `watchdog` | both | Took too long to start, to end or to answer the system. |
| `memoryPressure` | `background` | Was closed because the system needed the memory. |
| `cpuLimit` | `background` | Used more processor time than the system allows. |
| `lockedFile` | `background` | Was suspended while it held a lock on a file or a database. |
| `backgroundTask` | `background` | Did not end its background work in time. |

## What can surprise

- **A record stays.** Android keeps the last records of each app, 16 as a rule, until newer ones push them out. The same
  answer comes back on every start until the app's process ends again. Compare `time` with the last one seen, as the
  example does.
- **It is about the process, not about the game.** `native.requestExit()` closes the app's screen and leaves its process
  alive, so it makes no record. If the app starts again in that process, the answer is the same as before.
- **Only the app's main process counts.** A library can run a process of its own, and its end is not reported here.
- **Only the newest record is read, and the player may not have seen that process.** Android can start the app's process
  without its screen, for a push message or a job for example. When that process ends, its record hides the one before, a
  crash included. `importance` is a hint: it is then `"service"` or `"cached"`, for example, as it also is when a game in
  the background ends.
- **"available" does not prove an earlier game.** A Samsung phone can open a newly installed app by itself, without
  showing it, and stop it. The first start then reads `"userRequested"`. This was seen on Android 12.
- **The record does not say which version of the app ended.** After an update it can still be about the version before.
- **The engine's mark takes the place of the app's.** Android keeps one short text per process for the next start, the
  process state summary. In the two cases of `engineTag`, and only then, the engine writes its mark there and replaces
  what the app or a library had written. If the game starts again in the same process, after a change of the system's
  theme for example, the engine clears that text. A library that writes there after the engine removes the mark.
- **`"luaError"` can stand beside an ending that the error did not cause.** After an error in an `applicationExit` listener
  the message is not seen and the process goes on without the game. When the system ends it later, the mark is still there.
- **`os.exit()` can read `"crashNative"`.** The process can crash while it closes. On an Android 14 emulator it did every
  time, in the graphics driver, and Android recorded that crash.
- **An update** of the app reads `"userRequested"` before Android 14, and `"packageUpdated"` since.
- **"none" does not prove a first start.** When the device restarts soon after an ending, Android can lose all the
  records. This was seen on Android 13.

And about `exitReport`:

- **It can arrive late, or never.** Apple decides when to give a report: some time after a start, and not at every
  start. Do not wait for it.
- **The counts are of a day.** They do not say how the last run ended.
- **`from` and `to` are the period of the report,** not the time of a crash. Apple does not give that time.
- **A user who closes the app from the app switcher** counts as `normal`.
- **Only a listener gets reports.** The engine asks for them while an `exitReport` listener exists, and does not keep a
  report that came when nobody listened. Add the listener in `main.lua`.
- **Several reports can come at once,** one event each. A listener that removes itself at the first one loses the others.
- **Not in a simulator.** Apple gives reports on a real device only.

## Personal data

`description`, the trace and `terminationReason` are free text and bytes from the system. They can hold anything,
personal data included. The engine keeps and sends none of it. An app that sends them somewhere is responsible for what
they contain: send only the fixed words and the numbers.
