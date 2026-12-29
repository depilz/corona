# Lua debugger

The macOS Simulator and device debug builds carry MobDebug, a Lua debugger client. The app connects out to a
controller on your computer: ZeroBrane Studio, or any program that speaks MobDebug's protocol. The app starts the
debugger itself, with the same call everywhere:

```lua
local ok, mobdebug = pcall( require, "mobdebug" )
if ok then
    mobdebug.start( "127.0.0.1" )
end
```

`start( host [, port] )` connects to the controller at `host`, on port 8172 unless another is given. From then on
the controller sets breakpoints, steps, and reads and changes variables. Nothing starts the debugger unless the app
calls `start()`: there is no launch option and no setting for it.

Release builds and the shipped templates do not contain the module. There `require( "mobdebug" )` fails with
"module 'mobdebug' not found", and the `pcall` form above does nothing, so the call can stay in the code.

## macOS Simulator

Start the controller first: ZeroBrane Studio with its debugger server running, or any MobDebug controller listening
on port 8172. Then run the project in the Simulator; `start( "127.0.0.1" )` connects to it.

No file has to be copied into the project. When a project has a `mobdebug.lua` of its own, as ZeroBrane Studio's
Solar2D interpreter puts there, `require` loads that copy instead.

## Windows Simulator

The Windows Simulator has no built-in client. Copy `external/mobdebug/mobdebug.lua` from this repository into the
project and keep it out of release builds in `build.settings`:

```lua
settings =
{
    excludeFiles =
    {
        all = { "mobdebug.lua" },
    },
}
```

## Device debug builds

A device debug build is an app built with an engine compiled from this repository in its Debug configuration, with
the Lua project in `platform/test/assets2`:

- Android: the debug variant of the app project in `platform/android`. Its Lua project can also be passed with
  `-PcoronaSrcDir=<folder>`.
- iOS: the `template` target of `platform/iphone/ratatouille.xcodeproj`, run in its Debug configuration.

Apps built from the Simulator's Build menu or with CoronaBuilder use the release templates and have no debugger.

### Android

The debug variant of the app project has the INTERNET permission; the release variant and the template do not
change. Forward the port to the computer, then connect to the device's own address:

```
adb reverse tcp:8172 tcp:8172
```

```lua
mobdebug.start( "127.0.0.1" )
```

### iOS

Connect to the computer's address on the local network, for example `mobdebug.start( "192.168.1.20" )`. Add
`NSLocalNetworkUsageDescription` to the Info.plist of your Debug build. The first connection shows the Local Network
prompt; the app reaches the controller only once it is allowed.

## Breakpoints

The name the debugger sees for a Lua file is the full path of that file on the computer that compiled it, on a
device too, since the Lua files are compiled on the computer when the app is built. Set the base directory to the
project folder, with a trailing slash, and give breakpoints by the file's name inside it. In the protocol:

```
BASEDIR /path/to/project/
SETB main.lua 15
```

A file whose name was already relative when it was compiled, such as `lib/foo.lua`, is found by that name with or without
a base directory.

A breakpoint does not hit on the first line that runs after `start()`: the client is already waiting for the controller
there. Put it on a later line.

ZeroBrane Studio uses its project directory as the base. On macOS the client compares file names without regard to
case.

`tools/mobdebug-smoke/` holds a small project and a scripted controller that set one breakpoint, read a local and run
to the end; the usage line is at the top of `controller.py`.

## When no controller answers

- Nothing listens on the port, and no `adb reverse` forwards it: the connection is refused. `start()` prints
  "Could not connect to <host>:<port>: connection refused", returns `nil`, and the app runs on. An address that does
  not answer at all delays `start()` by up to two seconds.
- `adb reverse` is set but nothing listens on the computer: adb accepts the connection and then closes it. `start()`
  returns `true`, and the app's next line raises the error "Debugger connection closed".
- The controller quits while the app runs: the app runs on until it reaches a breakpoint, and that line raises
  "Debugger connection closed". When the app stands at a breakpoint as the controller quits, that line raises it at
  once.

Such an error is an ordinary Lua error: unless it is caught, it stops the code that was running.

While the app stands at a breakpoint it draws nothing and answers no touch. Do not leave it then on Android: when the app
goes to the background and its Lua code does not answer for four seconds, the engine ends the app's process, and the
debug session with it. Let the app run first; a breakpoint in an `applicationResume` listener hits when it comes back.

## Where there is no debugger

Apple TV builds and the Windows and Linux Simulators have no built-in client.

Whoever answers on the debugger's port can run any code in the app. Use the debugger only in a debug build and on a
network you trust.

## Checking a build for the debugger

`tools/GHAction/check_release_markers.sh` looks for the debugger in built artifacts: every `libcorona.so` of an `.aar`
or `.apk`, a `.so` or `.a`, a `.framework` or `.xcframework`, and template archives. It looks for two strings, and for
the loader symbol in static libraries:

- "Mobile Remote Debugger for the Lua programming language", inside the client;
- "solar2d-device-debugger", logged when the module is loaded.

```
tools/GHAction/check_release_markers.sh Corona.aar libplayer.a
tools/GHAction/check_release_markers.sh --expect-present <a debug build's libcorona.so>
```

By default every artifact must hold none, and the script exits 1 naming each hit. With `--expect-present` every
artifact must hold at least one. It exits 2 when an artifact cannot be read.

## RemDebug

The desktop Simulators still carry the older RemDebug debugger. Start the Simulator with the launch option
`-debug 1`; it connects to port 8171 and waits for the `debugger` controller from the Simulator's "Resource Library"
folder on macOS (`Corona.Debugger.exe` on Windows). One session runs at a time. A breakpoint hits only when the base
directory is given without a trailing slash, or when the breakpoint names the file's full path.
