# Lua debugger

The macOS Simulator and device debug builds carry MobDebug, a Lua debugger client. The app connects out to a controller
on your computer: any program that speaks MobDebug's protocol, such as ZeroBrane Studio. The app starts the debugger
itself, with the same call everywhere:

```lua
local ok, mobdebug = pcall( require, "mobdebug" )
if ok then
    mobdebug.start( "127.0.0.1" )
end
```

`start( host [, port] )` connects to the controller at `host`, on port 8172 unless another is given. From then on the
controller sets breakpoints, steps, and reads and changes variables. Nothing starts the debugger unless the app calls
`start()`: there is no launch option and no setting for it.

Whoever answers at that address and port can run any code in the app. Use the debugger only in a debug build and on a
network you trust.

Release engines and the shipped templates do not contain the module. There `require( "mobdebug" )` fails with
"module 'mobdebug' not found", and the `pcall` form above does nothing, so the call can stay in the code.

When a project has a `mobdebug.lua` of its own, `require` loads that copy instead. Such a copy is packed into every
build of the app, release builds too. Keep it out in `build.settings`:

```lua
settings =
{
    excludeFiles =
    {
        all = { "mobdebug.lua" },
    },
}
```

## Simulators

On macOS, start the controller, then run the project in the Simulator. No file has to be copied.

The Windows and Linux Simulators have no built-in client. On Windows, copy `external/mobdebug/mobdebug.lua` from this
repository into the project, with the `excludeFiles` entry above.

## Device debug builds

A device debug build is an app built with an engine compiled from this repository in its Debug configuration, with the
Lua project in `platform/test/assets2`, a folder that you create and that git ignores. Apps built from the Simulator's
Build menu or with CoronaBuilder use the release templates and have no debugger, and neither has any Apple TV build.

- Android: build the debug variant of the app project in `platform/android`. Its Lua project can also be passed with
  `-PcoronaSrcDir=<folder>`. Only this variant gets the INTERNET permission by itself. Run
  `adb reverse tcp:8172 tcp:8172`, then connect to `"127.0.0.1"`.
- iOS: run the `template` target of `platform/iphone/ratatouille.xcodeproj` in its Debug configuration. Connect to the
  computer's address on the local network, for example `"192.168.1.20"`, and add `NSLocalNetworkUsageDescription` to
  the Info.plist of your Debug build. The app reaches the controller only once the Local Network prompt is allowed.

## Breakpoints

The debugger knows a Lua file by its full path on the computer that compiled it, on a device too. Set the base directory
to the project folder, with a trailing slash, and give breakpoints by the file's name inside it. In the protocol:

```
BASEDIR /path/to/project/
SETB main.lua 15
```

- Write the folder as the Simulator or the build was given it: a path through a symbolic link does not match the real
  one.
- A file compiled under a relative name, such as `lib/foo.lua`, is found by that name with or without a base directory.
- The first line that runs after `start()` cannot be a breakpoint: the client already waits for the controller there.
- A breakpoint inside a coroutine hits only when the coroutine's function calls `mobdebug.on()` first, or when the app
  called `mobdebug.coro()` before it made the coroutine with `coroutine.create`.

`tools/mobdebug-smoke/` holds a small project and a scripted controller that set one breakpoint, read a local and run
to the end; the usage line is at the top of `controller.py`.

## When no controller answers

- Nothing listens on the port, and no `adb reverse` forwards it: `start()` prints
  "Could not connect to <host>:<port>: connection refused" and the app runs on. An address that does not answer at all
  delays `start()` by about two seconds.
- `adb reverse` is set but nothing listens on the computer: `start()` returns `true`, and the app's next line raises
  the error "Debugger connection closed".
- The controller quits: the app runs on until it reaches a breakpoint, and that line raises the same error. An app that
  already stands at a breakpoint raises it at once.

It is an ordinary Lua error: unless it is caught, it stops the code that was running.

## Leaving the app at a breakpoint

While the app stands at a breakpoint it draws nothing and answers no touch. On Android, do not leave it then: when the
app goes to the background and its Lua code does not answer for four seconds, the engine ends the app's process, and the
debug session with it. Let the app run first; a breakpoint in an `applicationResume` listener hits when it comes back.

## Checking a build for the debugger

```
tools/GHAction/check_release_markers.sh Corona.aar libplayer.a
tools/GHAction/check_release_markers.sh --expect-present <a debug build's libcorona.so>
```

The script exits 1 and names each hit when an artifact holds the client; with `--expect-present`, when one does not. It
exits 2 when it cannot read an artifact. The top of the script lists the kinds it takes. It looks for the client's
loader symbol in static libraries, and everywhere for two strings:

- "Mobile Remote Debugger for the Lua programming language", inside the client;
- "solar2d-device-debugger", logged when the module is loaded.

It does not look at the app's own Lua files.

## RemDebug

The desktop Simulators still carry the older RemDebug debugger. Start the Simulator with `-debug 1`: it connects to the
`debugger` controller of the "Resource Library" folder (`Corona.Debugger.exe` on Windows) on port 8171. A breakpoint
hits only when the base directory has no trailing slash, or when the breakpoint names the file's full path.
