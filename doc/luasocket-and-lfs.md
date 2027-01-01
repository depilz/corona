# LuaSocket 3.1.0 and LuaFileSystem 1.9.0

What changes for an app that uses `require( "socket" )`, its modules such as `socket.http`, or `require( "lfs" )`.

| Platform                                                                 | LuaSocket | LuaFileSystem |
|--------------------------------------------------------------------------|-----------|---------------|
| Android, iOS, tvOS, macOS, Windows (the Simulator and CoronaBuilder too) | 3.1.0     | 1.9.0         |
| HTML5                                                                    | none      | 1.9.0         |
| Linux                                                                    | 3.0-rc1   | 1.5.0         |

`socket._VERSION` and `lfs._VERSION` say which one an app has.

Both new versions are modified copies, not the plain releases: the engine keeps some of its own behaviour on top of
them. A program that works today keeps its answers, except for what this page lists.

## What works now

- `sendto` to an IP address on a fresh `socket.udp()`. It always failed with `refused`. A host name still fails: get its
  address first with `socket.dns.toip`. The next section says what comes with this repair.
- `http.request` with a `host` and no `url`. It raised an error.
- `http.request` with a body and no `content-length` header. The body is sent chunked, as before, and a header now
  says so.
- `setoption` and `getoption` with a long unknown name. They raise a Lua error; on macOS they ended the app.
- `lfs.attributes( path, "blocks" )` and `lfs.attributes( path, "blksize" )` give those two values. They gave the
  permissions and the number of blocks.
- A failed `lfs.attributes` says why, for example "No such file or directory".
- `lfs.currentdir` in a folder whose path is longer than 1,024 characters. On macOS it failed.
- On Windows, `lfs.touch` with a path that has letters outside the system's own language. It failed with "No such file
  or directory".
- On Windows, `lfs.link`. It always failed. A symbolic link needs a program that runs as administrator; Windows'
  developer mode is not enough.
- The garbage collection of a socket or an lfs folder lock whose metatable was replaced with `debug.setmetatable`. It
  raised an error, which could end the app. Now it prints one line to stderr the first time and frees nothing.

## What a program may have to change

### After `sendto` on a fresh `socket.udp()`

The send now works, and from then on the socket has an address of its own. That changes three things:

- **A later bind fails.** `setsockname` returns `nil` and a message. Bind before the first send.
- **`receive` waits.** Without a timeout it waits for an answer, and the app stands still meanwhile. It used to
  return an empty string at once. Call `settimeout` before `receive`: with `settimeout( 0 )` it returns `nil` and
  `"timeout"` at once when nothing has arrived.
- **The socket is IPv4 or IPv6**, like the address it sent to. A `setpeername` or `sendto` to an address of the other
  kind fails. Use one socket for each kind: `socket.udp4()` takes only IPv4 addresses and `socket.udp6()` only IPv6
  ones.

This sends, and looks for answers without waiting:

```lua
local socket = require( "socket" )

local udp = socket.udp4()
udp:setsockname( "*", 0 ) -- 0: the system chooses a free port
udp:settimeout( 0 )
udp:sendto( "hello", "127.0.0.1", 9999 )

timer.performWithDelay( 100, function()
    local data, host, port = udp:receivefrom()
    if data then
        print( data, host, port )
    end
end, 0 )
```

It works with LuaSocket 3.0-rc1 too. Keep `udp4` in it: on a Mac, binding a `socket.udp()` to `"*"` makes an IPv6
socket, in both versions, and a `sendto` to an IPv4 address then fails.

### Elsewhere

- **A server that does not take a chunked body.** Give the request a `content-length` header. The body is then sent
  without chunks.
- **Code that worked around the wrong `blocks` and `blksize`.** Remove the workaround. For code that runs with both
  versions, `lfs.attributes( path ).blocks` and `.blksize` are right in both. Windows has neither value.
- **Code that compares error messages.** Some have other words. In lfs, compare the error number instead, where there
  is one: see below.
- **A server that looks at the User-Agent.** It holds the LuaSocket version, so it changes. To send your own, give
  the request a `user-agent` header. The X-Mailer of a mail sent with `socket.smtp` holds the version too.

## What is new

- More socket options, among them `recv-buffer-size`, `send-buffer-size`, `tcp-keepintvl` and `tcp-keepcnt`, and on
  Android and Windows `tcp-keepidle`.
- `maxredirects` in the table given to `http.request`: how many redirects it follows. Without it the limit is 5, as
  before.
- `ltn12.source.table`, a source that gives the strings of an array one by one.
- In lfs, a failed call such as `lfs.mkdir` or `lfs.attributes` returns the system's error number as a third result:
  2 when the path does not exist, 17 when it already does. On HTML5 those two are 44 and 20. In LuaFileSystem 1.5.0 only
  `lfs.link` returns it.
- The table that `lfs.symlinkattributes( path )` makes has a `target` field: the path that the link names. Windows does
  not have it.
