# Android optional libraries

Some libraries that every Android app used to carry are left out when the app does not need them. Each section says
when a library is left out, who may notice, and the one line that brings it back.

## Multidex

From Android 5.0 (API 21) on, the system loads every code file of an app by itself. So an app whose minimum is 21 or
later no longer carries the `androidx.multidex` library, and its manifest no longer names the library's Application
class, `androidx.multidex.MultiDexApplication`. The minimum is the one the build ends with: `minSdkVersion` in
`build.settings`, raised by a plugin's or the app's `corona.gradle`, or raised to 23 by `supportsFoldables`. Below 21,
the default of 15 included, the app is built as before.

Only an app that uses the library without declaring it may notice:

- In a prebuilt plugin, or in an Application class that comes in a `.jar` or `.aar`, the build gives no warning. If the
  library is used when the app starts, the app closes at start; if a plugin uses it when Lua loads the plugin, `require`
  fails with a runtime error.
- In the Java code of a Native project, the build stops with `package androidx.multidex does not exist`.

One line in the plugin's or the app's `corona.gradle` fixes both:

```
dependencies { implementation("androidx.multidex:multidex:2.0.1") }
```

## Licensing

Google's licensing library and the "google" provider of the Lua `licensing` library are in every app by default. An
app that never checks its licence can leave them out with one key in `build.settings`:

```
settings = { android = { usesGoogleLicensing = false } }
```

Only the boolean `false` leaves them out. Any other value, the string `"false"` and `0` included, keeps them, and the
Simulator warns about a value that is not a boolean. In an app without them, `licensing.init("google")` raises a Lua
error that `pcall` catches; the engine's own call at start is already wrapped, so the app starts as before.

An app that gets its expansion files through the "google" provider must not set the key: the provider's functions for
finding and loading them are left out with it, and nothing warns about that, not even with `usesExpansionFile`. Removing
the line, or setting it to `true`, brings both back.
