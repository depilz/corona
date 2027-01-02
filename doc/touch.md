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

## Freeing every focus when multitouch is switched

`stage:setFocus` keeps one focus for all touches with multitouch off, and one per finger with it on. When an app
switches multitouch while an object holds a focus, that focus can stay on its object after the touch that took it is
over. Set `freeFocusOnMultitouchSwitch` to `true` to free every focus, of both kinds, whenever
`system.activate( "multitouch" )` or `system.deactivate( "multitouch" )` really turns multitouch on or off:

```lua
application = {
    content = {
        freeFocusOnMultitouchSwitch = true,
    },
}
```

No event is sent, and the next touch reaches the object under it. Activating multitouch when it is already on, or
deactivating it when it is already off, frees nothing. Without the key, nothing changes.

## The points batched between two moves

A screen reports a finger more often than the engine draws a frame, so one `"moved"` event can stand for several
points. Set `touchSamples` to `true` to get those points in `event.samples`:

```lua
application = {
    content = {
        touchSamples = true,
    },
}
```

Each `"moved"` event then carries a list, oldest first, with the event's own point last. It always holds at least one
entry, also where nothing is batched, as in the Simulator. Other phases have no `event.samples`, and neither has a
`"relativeTouch"`:

```lua
local function onTouch( event )
    if event.phase == "moved" then
        for i = 1, #event.samples do
            local sample = event.samples[i]
            print( sample.x, sample.y, sample.time )
        end
    end
    return true
end
Runtime:addEventListener( "touch", onTouch )
```

- `x` and `y` are in content units and keep their fraction. On Android `event.x` and `event.y` are cut to whole screen
  pixels, so the last entry can differ from them by less than one screen pixel. Android may also compute the last
  point rather than measure it. A measured point of the same millisecond, or older, is then left out of the next list.
  To use only measured points, leave out the last entry when there is more than one.
- `time` is on the clock of `event.time`, and the last entry's equals it. On iOS `event.time` is the time of
  dispatch, so the times there are right between themselves and all shifted by the same delay.
- On Android, times do not go back from one `"moved"` to the next of the same finger, unless the app was paused in
  between. The `"ended"` or `"cancelled"` that follows can be up to about 1 ms earlier than the last `"moved"`. On iOS,
  after a hitch, an event's first point can be older than the event before it.
- After a hitch the list is longer. There is no cap and no extra event.

Without the key, nothing changes.
