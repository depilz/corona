# Undefined symbols on iOS

An iOS app that uses plugins is linked with `-Xlinker -undefined -Xlinker dynamic_lookup`. With that flag, a symbol
that no library provides does not fail the link: it is left for the loader to find when the app runs, and if nothing
loaded has it, the app fails there.

## Turning the flag off

In `build.settings`:

```lua
settings =
{
	iphone =
	{
		allowUndefinedSymbols = false,
	},
}
```

Then a symbol that no library provides fails the link, and the linker names it. Only the boolean `false` acts. When
the key is absent, or has any other value, the app is linked as before.

With the key set to false, a plugin that relied on the flag without asking for it fails the link, and the linker names
the missing symbol. Fix the plugin, or have it ask for the flag.

The key acts on iOS builds made by the Corona Simulator, for the device and the Simulator SDK, and on native projects,
on the device and Simulator lines of the generated xcconfig. In both, `settings.ios` is read in place of
`settings.iphone` when it is there, as for the other iOS settings.

## A plugin that needs the flag

A plugin that relies on the flag says so in its `metadata.lua`:

```lua
return { plugin = { format = 'staticLibs', staticLibs = { 'plugin_example' }, allowUndefinedSymbols = true } }
```

One such plugin keeps the flag for the whole app, and the build log names it:

```
Undefined symbols stay allowed, a plugin asks for it: <plugin folder>
```

In a native project the plugin keeps the flag only for the SDK whose package asks for it.

## What does not change

- A Corona Simulator build of an app without plugins is already linked without the flag.
  A native project's xcconfig carries the flag for both SDKs whether or not the app uses plugins,
  and setting the key to false removes it there too.
- tvOS is never linked with the flag.
- A build template that predates this setting ignores the key and links as before.
