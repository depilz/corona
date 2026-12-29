# Touch

How the engine reports a touch in the cases its phases alone do not make clear.

## A finger the system rejects is "cancelled"

A touch ends with one of two phases:

- `"ended"`: the finger was lifted. A tap or a drag that ends this way is complete.
- `"cancelled"`: the touch was taken away before it could complete. Let go of what the finger held, as on `"ended"`,
  but do not count it as a tap or a finished drag.

On Android 13 (API 33) and newer, the system can reject one finger while others stay on the screen, a resting palm for
example. That finger now reaches Lua as `"cancelled"`. Older engines reported it as `"ended"`, as if it had been
lifted, so a palm could press a button. This holds with multitouch on and off. When the rejected finger is the last
one on the screen, Android cancels the whole touch, and that was already `"cancelled"`. Older Android versions never
reject one finger this way, and nothing changes on other platforms.

A handler that lets go only on `"ended"` should let go on both:

```lua
if event.phase == "ended" or event.phase == "cancelled" then
    -- let go
end
```

With multitouch on, the engine frees a finger's focus on `"cancelled"` as on `"ended"`. With it off, a focus the app
frees only on `"ended"` stays on its object, which then gets the next touch until that one ends.
