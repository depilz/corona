# relativeChunkNames

`relativeChunkNames` names each of the project's own Lua files, in a packaged build, by its path from the project
folder instead of the absolute path of the machine that built it. It is off unless the project turns it on.

```lua
settings =
{
    build =
    {
        neverStripDebugInfo = true,
        relativeChunkNames = true,
    },
}
```

## What changes

With the key on, the chunk name of `lib/foo.lua` is `@lib/foo.lua`, with `/` separators, for the file's main chunk and
every function in it. Error messages and stack traces then read `lib/foo.lua:12:` instead of
`/Users/<name>/project/lib/foo.lua:12:`, so they are the same on every build machine.

- Only builds that keep debug information carry chunk names, so the key matters only with
  `neverStripDebugInfo = true`. In a stripped build it changes nothing.
- A file in a linked folder is named by the path `require` uses: `<link>/foo.lua`.
- Two files with one name in different folders keep different names, because the whole path is kept.
- A file that does not compile fails the build with the same message as before, which names its full path.
- Lua still shortens a name longer than 60 characters in messages, as it does today.
- With the key absent, `false`, or any value that is not a boolean, the build is the same as before, byte for byte.

## Where it applies

It applies to the project's own Lua files in builds for iOS, tvOS, macOS and Android made on a Mac by the Simulator or
by CoronaBuilder. In a macOS build, the Lua files of plugins are named by their path from the plugin's folder.

These keep absolute names: every build made on Windows, whatever its target; Linux and HTML5 builds; builds made
directly with Gradle; the Lua files of plugins on Android and iOS; the `main.lua` of a Live Build; and the Simulator,
which runs the project's source files. Android and iOS compile `config.lua` again without debug information, so it
carries no name at all.
