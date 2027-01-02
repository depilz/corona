# How the app ended the last time

When the system closes an app, or the app crashes, the app cannot say so at that moment. On Android 11 and newer, the
system keeps a record of how each of the app's processes ended, and two `system.getInfo` keys read it after the next
start:

- `system.getInfo( "previousExit" )` returns a table that says how the app ended.
- `system.getInfo( "previousExitTrace" )` returns the trace that Android kept of that ending, or `nil`.

The engine reads the record only when the app asks, and asks Android again on each call.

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
| `pss`, `rss` | The memory the process used, in kB, when Android last measured it. Absent when Android never did, which is common after a short run. |
| `engineTag` | Set when the engine ended the app, or was about to: `"luaError"` or `"stuckSuspend"`. Absent otherwise. |

The reasons:

| `reason` | `code` | What happened |
|---|---|---|
| `"unknown"` | 0 | Android does not know. A reason newer than this engine also reads `"unknown"`, with its own `code`. |
| `"exitSelf"` | 1 | The app ended its process itself, with `os.exit()` for example. |
| `"signaled"` | 2 | A signal ended it. Some devices report a kill for lack of memory this way, with `exitStatus` 9. |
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

iPhone and iPad answer `"unsupported"` because iOS does not tell an app how its last run ended.

## What can surprise

- **A record stays.** Android keeps the last records of each app, 16 as a rule, until newer ones push them out. The same
  answer comes back on every start until the app's process ends again. Compare `time` with the last one seen, as the
  example does.
- **It is about the process, not about the game.** `native.requestExit()` closes the app's screen and leaves its process
  alive, so it makes no record. If the app starts again in that process, the answer is the same as before.
- **Only the app's main process counts.** A library can run a process of its own, and its end is not reported here.
- **The engine's mark takes the place of the app's.** Android keeps one short text per process for the next start, the
  process state summary. In the two cases of `engineTag`, and only then, the engine writes its mark there and replaces
  what the app or a library had written.
- **An update** of the app reads `"userRequested"` before Android 14, and `"packageUpdated"` since.
- **"none" does not prove a first start.** When the device restarts soon after an ending, Android can lose all the
  records. This was seen on Android 13.

## Personal data

`description` and the trace are free text and bytes from the system. They can hold anything, personal data included.
The engine keeps and sends none of it. An app that sends them somewhere is responsible for what they contain: send only
the fixed words and the numbers.
