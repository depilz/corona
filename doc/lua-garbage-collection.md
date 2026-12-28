# Lua garbage collection settings

Two keys in the `application.content` table of `config.lua` change when the engine runs Lua's garbage collector. Both
are off when absent: the engine then collects as it always did.

```lua
application = {
    content = {
        errorCollectInterval = 1000, -- ms
        idleGcBudget = 1,            -- ms per frame
    },
}
```

An engine without these keys ignores them.

## errorCollectInterval

After a Lua error that the engine catches, in a listener, a timer or a network callback, it runs a full garbage
collection. A listener that fails in every frame then costs a full collection in every frame.

- A number of milliseconds. When it is above 0, a caught error forces the full collection only if at least that long
  has passed since the last one an error forced. The first error always collects.
- Absent, 0, negative or not a number: a full collection after every caught error, as before.

Errors are caught and reported as before. What a skipped collection would have freed is left to the collector's normal
work, so memory can stay higher for a while after an error.

## idleGcBudget

After each frame is rendered, the engine runs garbage collector steps in the time the frame has left, up to this many
milliseconds. Only the engine runs after the frame is rendered, so an app or a plugin cannot do this itself.

- A number of milliseconds per frame. Absent, 0, negative or not a number: off.
- The time allowed is the budget, or what the frame interval (from `fps`) has left less 1 ms, whichever is smaller.
  A frame already over its interval gets no steps. No step runs while the app is suspended.
- The engine stops stepping in that frame when the time is spent, when a step ends a collection cycle, or when a
  finalizer raises an error. The error is logged and the app goes on.
- After a cycle that these steps ended, they rest until the Lua heap has grown by a quarter. An app that allocates
  nothing pays nothing.
- The budget is time, not a count of steps or bytes.

What it costs:

- Up to the budget in each frame while a cycle is under way, on top of the frame's own work.
- One step can take longer than the budget. The end of a cycle's marking cannot be cut, and neither can the marking of
  one table. On a Galaxy A21s with a 50 MB Lua heap, in an app that made 400 small tables a frame, the longest of the
  three frames after a list of 300,000 numbers took 44 to 53 ms (median) with a budget of 4, and 16 ms with 1 or with
  the key off.
- The engine does not see how long the graphics chip needs for the frame. In a scene limited by that chip, the steps can
  take time the frame does not have. Start with 1 ms and measure before you raise it.
- A step starts the collector again when the app stopped it with `collectgarbage("stop")`. An app that keeps the
  collector stopped should not set the key.
- Before its first step in a frame, the engine forgets the work the collector owes after a large allocation in the
  middle of a cycle. Without that, one step would run until the debt is paid. The collector's own pacing then does
  less, so the heap can grow larger between cycles.
- Where the frame is drawn apart from its update (the Mac Simulator, macOS apps and Windows), the steps run after the
  update.
