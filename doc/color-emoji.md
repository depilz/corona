# Emoji in their own colors

`display.newText()` and `display.newEmbossedText()` draw an emoji as a flat shape in the text's color. With
`colorEmoji`, emoji keep their own colors, and the letters around them keep the fill, color and effects of the text.
It is off by default.

It works on iOS, tvOS, macOS and Android. Windows, Linux and HTML5 ignore it and draw emoji as before.

## For every text

```lua
-- config.lua
application = {
	content = {
		colorEmoji = true,
	},
}
```

## For one text

The same name in the table of `display.newText()` or `display.newEmbossedText()` wins over `config.lua`. It is read
when the text is created and cannot be changed later. A value that is not `true` or `false` is ignored, with a warning.

A shadow made of a second text needs it: without `colorEmoji = false`, the copy shows the emoji again, in color.

```lua
local shadow = display.newText{ text = "Well done 🎉", x = 162, y = 102, fontSize = 30, colorEmoji = false }
shadow:setFillColor( 0, 0.5 )
local title = display.newText{ text = "Well done 🎉", x = 160, y = 100, fontSize = 30 }
```

## Symbols that turn dark

With the key on, the system also draws these symbols in a dark color of its own, and black shapes such as ⚫ too:

`✔️ ©️ ®️ ™️ ✖️ ➕ ➖ ➗ 〰️`

They no longer follow the text's color, so they are hard to see on a dark background. U+FE0E after a symbol asks for
its plain form, which follows the text's color: `"\226\156\148\239\184\142"` is a plain `✔`.

The system decides which characters have colors. ♥ ☀ ☺ ❤ without U+FE0F are colored on Android and stay letters on Apple
platforms.

## What does not reach the emoji

The fill color, gradient and image fills, effects, strokes and the relief of embossed text change only the letters. An
emoji in an embossed text is drawn once, on top. Position, size, rotation, `alpha` and the blend mode reach both.

The alpha of the fill color does reach the emoji: `title:setFillColor( 1, 0, 0, 0.5 )` makes them half transparent,
but not red. A text whose fill is `nil` shows no emoji.

With `isHitTestMasked = true`, a tap on an emoji counts as outside the letters.
