# Handling project changes in the macOS Simulator

When a file in the project folder changes, the macOS Simulator restarts the app, asks first, or ignores the change,
as its preference "Relaunch Simulator when project is modified?" says. A restart loses the app's state. With notify
mode, the Simulator first tells the running app which files changed, and the app can handle the change itself, for
example by reloading those modules, and keep its state.

## Turning it on

Start the Simulator with the launch option `-notifyProjectChanges YES`:

```sh
"Corona Simulator.app/Contents/MacOS/Corona Simulator" -notifyProjectChanges YES -project <folder>/main.lua
```

The option counts for that run only: it is never saved, and the Preferences window does not show it. Without it the
Simulator behaves as before. The Windows Simulator does not have it.

## The event

For each batch of changes, the Simulator dispatches one `projectFilesChanged` event on `Runtime`. Its `files` field is
an array of the changed paths, relative to the project folder, with `/` between folders, each path once, in the order
the system reported them. A removed file is listed too. The Simulator watches the same files as before: files whose
name or folder starts with a dot, and files that end in `.bak`, `.tmp` or `.orig`, are not reported. It does not
filter by file type: the app decides what it can handle.

A listener that returns `true` has handled the change, and the Simulator does nothing more. In every other case the
relaunch preference decides, as without the option:

- no listener, or a listener that returns anything but `true`;
- a listener that raises an error;
- the app is not loaded yet, or is suspended;
- a changed path is not inside the project folder.

Saving a file several times quickly can give several events. A change made while the Simulator's "Project has been
modified" alert is open is not reported.

## Example

```lua
Runtime:addEventListener("projectFilesChanged", function(event)
    for _, file in ipairs(event.files) do
        if not file:match("%.lua$") then
            return -- an image or a config file changed: let the Simulator restart
        end
    end
    for _, file in ipairs(event.files) do
        package.loaded[file:gsub("%.lua$", ""):gsub("/", ".")] = nil
    end
    -- rebuild the current screen here so it requires the changed modules again
    return true
end)
```
