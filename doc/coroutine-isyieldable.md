# coroutine.isyieldable

`coroutine.isyieldable` tells whether `coroutine.yield` would succeed at the point where it is called. It is Lua 5.3's
function, written for Lua 5.1's call counters.

```lua
local canYield = coroutine.isyieldable()
```

It takes no arguments and returns a boolean.

## When it is true

- It is `false` on the main thread: the code of `main.lua` and every listener the engine calls.
- In a coroutine, it is `true`, except across a C call made since the coroutine was resumed. Lua 5.1 cannot yield
  across those, so there it is `false`:
  - inside `pcall` or `xpcall`;
  - inside a metamethod, such as `__index`;
  - inside the iterator function of a generic `for`;
  - inside a function that a C function calls, such as the callback of `string.gsub` or `table.sort`.
- It is `true` again once that call has returned: after a `pcall` that caught an error, for instance.
- A coroutine resumed from another coroutine, or from inside a `pcall`, is judged by its own calls only.

Where it is `false`, `coroutine.yield` raises `attempt to yield across metamethod/C-call boundary`. It never changes
what `coroutine.yield` does.

## Example

Code that can run both inside and outside a coroutine can give the frame back only where it is allowed to:

```lua
local function checkpoint()
    if coroutine.isyieldable() then
        coroutine.yield()
    end
end
```

## Older engines

An engine without this function has no `coroutine.isyieldable`, so code that must run there too can check for it:

```lua
if coroutine.isyieldable then
    -- it can ask before yielding
end
```
