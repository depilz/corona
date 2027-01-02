# Android app category

`android.appCategory` in `build.settings` writes Android's
[`android:appCategory`](https://developer.android.com/guide/topics/manifest/application-element#appCategory)
attribute on the app's `<application>` element.

```lua
settings =
{
	android =
	{
		appCategory = "game",
	},
}
```

## Values

The value is a string, one of:

`accessibility`, `audio`, `game`, `image`, `maps`, `news`, `productivity`, `social`, `video`

Any other value, and a value that is not a string, is ignored: nothing is written, as if the key were absent. The build does not
show a warning for it, so check the spelling.

Without the key nothing is written, as before.

## `isGame`

`isGame = true` writes `android:isGame="true"` as before, and now also writes the `game` category, unless `appCategory` names
another one:

| `build.settings`                              | Written on `<application>`                              |
| --------------------------------------------- | ------------------------------------------------------- |
| neither key                                   | nothing                                                 |
| `isGame = true`                               | `android:isGame="true" android:appCategory="game"`      |
| `isGame = true, appCategory = "audio"`        | `android:isGame="true" android:appCategory="audio"`     |
| `appCategory = "video"`                       | `android:appCategory="video"`                           |
| `isGame = true, appCategory = "unknown"`      | `android:isGame="true" android:appCategory="game"`      |

An app that already sets `isGame = true` therefore gets the `game` category with no change to its `build.settings`.

## What `game` changes on large screens

From Android 16 (API level 36), for an app that targets that level, Android ignores the app's orientation, resizability and
aspect-ratio limits on displays whose smallest width is 600 dp or more, such as tablets and unfolded foldables. Apps in the `game`
category are exempt from that rule: Android keeps honouring their limits, and shows them in a box when the display does not match.
`android:isGame` alone does not give the exemption; the category does.

The category does not replace supporting large screens. It only keeps the old behaviour for a game: an app that is not a game should
not claim the category for it, and an app that supports every window size and orientation does not need it. Android's guide on
[large screens](https://developer.android.com/develop/ui/compose/layouts/adaptive/app-orientation-aspect-ratio-resizability)
describes the rule and its exemptions.
