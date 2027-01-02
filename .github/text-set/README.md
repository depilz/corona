# Text set

A small Solar2D project that draws the same texts with two versions of the engine, and a script that compares them.
Use it before and after a change to how `display.newText` measures or draws.

It never compares with stored pictures: the system fonts differ between versions of an operating system. It always
compares two runs on the same machine and the same system.

Files:

- `main.lua`: the texts, and the code that draws each one alone and saves its picture and its numbers.
- `config.lua`, `plant.lua`: settings that the script changes in the copy it runs.
- `../scripts/text-set.py`: the script. It needs Python 3 and nothing else.

The set holds 37 texts: many scripts, both directions, emoji, spaces and line breaks. Each one is drawn with the system
font and its bold one, in three sizes, with no width and with two widths, and with `left`, `center`, `right`, `start`
and `end`. Two more rows per text have a fixed height and `xScale` 2. That is 3,404 rows, named
`<direction>-<text>.<font>.<size>.w<width>.<align>`.

## macOS Simulator

```sh
python3 .github/scripts/text-set.py mac --simulator "<old>/Corona Simulator.app/Contents/MacOS/Corona Simulator" old
python3 .github/scripts/text-set.py mac --simulator "<new>/Corona Simulator.app/Contents/MacOS/Corona Simulator" new
python3 .github/scripts/text-set.py compare old new
```

It runs a copy of the Simulator that does not come to the front. `--scale 2` draws two pixels per content unit.

The macOS Simulator draws text with AppKit. It says nothing about iOS, which uses UIKit.

## Android emulator

Pack the project once with each engine, under two package names, and install both on one emulator that allows
`adb root` (the "Google APIs" images do; the "Google Play" ones do not).

```sh
python3 .github/scripts/text-set.py project my-project            # --scale 2 and --physical as needed
python3 .github/scripts/text-set.py android --serial emulator-5554 --package com.example.old old
python3 .github/scripts/text-set.py android --serial emulator-5554 --package com.example.new new
python3 .github/scripts/text-set.py compare old new
```

`android` empties the documents folder of the package it is given.

## What `compare` and `check` say

`compare` lists each row whose picture, width, height or `baselineOffset` differs, and exits with 1 if there is one.
`--expect '<pattern>'` names rows that may differ, such as `'*.end*'`; it prints how many rows each pattern took.

Each picture has a frame around the text's box, as wide as one font size, so that ink outside the box is seen too.
`compare` counts the pixels that differ inside the box and outside it. A change that stops cutting glyphs at the box
shows as new ink outside; `--new-ink-outside` accepts that and nothing else, and never ink below a fixed height that
the text does not fit. In the rows with `xScale` 2, the outermost row or column of the box then blends with the pixels
outside; such rows are accepted if the same text gains ink outside at `xScale` 1 too, and listed one by one.

`check <run> --sides physical` needs no second run. It looks at the texts with a width and says whether each line touches
the side that its alignment names. With `--sides reading`, `left` and `right` are the start and the end of each
paragraph, which is what Android does unless `physicalTextAlign` is `true` in `config.lua`.

## Before you trust a result

Two runs of the same engine must give 0 differences, and a planted mistake must be found:

```sh
python3 .github/scripts/text-set.py mac --simulator "<old>/Corona Simulator.app/Contents/MacOS/Corona Simulator" again && python3 .github/scripts/text-set.py compare old again
python3 .github/scripts/text-set.py mac --simulator "<old>/Corona Simulator.app/Contents/MacOS/Corona Simulator" --plant shift moved && python3 .github/scripts/text-set.py compare old moved
```

`--plant shift` moves one text by one pixel, and `--plant shade` draws one a single step darker. Each must give exactly
1 difference.
