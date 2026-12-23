# Plugin lock

When it builds an app, the plugin collector gathers one `data.tgz` archive per plugin. It finds
each one in the local plugin storage, the plugin directories or a custom collector. The plugin
lock is an opt-in check of those archives. Every archive the collector gathers must have the
sha256 a lock file records for it. A tag re-created with other bytes, a re-uploaded archive or an
old cached copy then stops the build and is not packed into the app.

Without the lock, the collector works as before.

## Turning it on

Set the environment variable `SOLAR2D_PLUGIN_LOCK` to the absolute path of a lock file:

```sh
export SOLAR2D_PLUGIN_LOCK=/path/to/plugins-lock.json
```

The variable is read by the collector itself. That way it covers every build that gathers plugins,
including Android builds run through Gradle.

- **Unset:** no hashing, no deleting, no extra output. The collector works as before.
- **Set, but the file cannot be read or parsed, or its `format` is not `1`:** the build fails.

## The lock file, format 1

A JSON object:

```json
{
  "format": 1,
  "plugins": {
    "com.example/plugin.sample": {
      "sha256": {
        "android": "<64 lowercase hex digits>",
        "iphone": "<64 lowercase hex digits>"
      }
    }
  },
  "strict": true
}
```

- `format`: must be `1`.
- `strict`: `true` or `false`; see below.
- `plugins`: one entry per plugin, keyed `<publisherId>/<plugin name>`, as in `build.settings`.
  - `sha256`: the hex sha256 of the plugin's `data.tgz`, keyed by the platform name of the
    archive (`iphone`, `android`, `lua`, …). A plugin that has no archive for a platform has no
    hash for it.

The collector reads only `format`, `strict` and each entry's `sha256`. It ignores every other key,
so a tool that writes the lock may keep its own data beside them.

## What the collector does with a lock

For each plugin a build asks for:

1. Before trying any source, it deletes an old `<destination>/<plugin>/data.tgz` left by an
   earlier build.
2. As soon as a source delivers the archive, it hashes the file. When the lock has a hash for
   that platform and the file differs from it, the collector deletes the file and stops the whole
   collection. It tries no other source and no fallback platform.
3. With `"strict": true` it also stops when:
   - a gathered archive has no hash in the lock for its platform, or the plugin has no entry at
     all;
   - a plugin of this build has a hash in the lock for one of the platforms it may be gathered for
     (the build's platform and its fallbacks, such as `lua`) but no archive was gathered.

Entries for plugins the build does not ask for are ignored. With `"strict": false`, an archive the
lock has no hash for is accepted.

Custom collectors (`Collectors/*.lua` in the plugin storage) are local code that the lock does not
cover. The archives they deliver are checked like any other.

## When the build stops

The collector prints a line that starts with:

```
error: plugin lock:
```

followed by the plugin (`<publisherId>/<plugin name>`) and the platform. For a refused archive it
also gives the expected and the actual sha256 and the `Caches` folder of the plugin storage that
holds downloaded copies.

- If the lock is right and the cached copy is old, delete that `Caches` folder and build again.
- If the archive changed on purpose, record the new sha256 in the lock.
