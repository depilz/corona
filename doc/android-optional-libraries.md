# Android optional libraries

Some libraries that every Android app used to carry are left out when the app does not need them. Each section says
when a library is left out, who may notice, and the one line that brings it back.

## Multidex

From Android 5.0 (API 21) on, the system loads every code file of an app by itself. So an app whose minimum is 21 or
later no longer carries the `androidx.multidex` library, and its manifest no longer names the library's Application
class, `androidx.multidex.MultiDexApplication`. The minimum is the one the build ends with: `minSdkVersion` in
`build.settings`, raised by a plugin's or the app's `corona.gradle`, or raised to 23 by `supportsFoldables`. Below 21,
the default of 15 included, the app is built as before.

Only an app with a prebuilt plugin that uses the library without declaring it may notice, and the build gives no
warning. If the plugin uses the library when the app starts, the app closes at start; if it uses it when Lua loads the
plugin, `require` fails with a runtime error. One line in the plugin's or the app's `corona.gradle` brings it back:

```
dependencies { implementation("androidx.multidex:multidex:2.0.1") }
```
