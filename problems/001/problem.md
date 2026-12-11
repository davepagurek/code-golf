---
title: Braille Bitmap
tags: [strings, bits, grids]
---

Unicode has a block of Braille characters, U+2800 to U+28FF. Each one is a cell of 8 dots arranged in 2 columns and 4 rows, and each dot is either raised or not. That makes them handy for drawing black and white images in plain text, at 8 pixels per character.

Write a function `f` that takes a bitmap and returns it drawn with Braille characters.

**Input.** A string of rows separated by `"\n"` (no trailing newline). Each row is made of the characters `"1"` (a raised dot) and `"0"` (a flat one). All rows have the same length, between 1 and 20 characters, and there are between 1 and 12 rows.

**Cells.** Cut the bitmap into cells of 2 pixels across and 4 pixels down, starting at the top left. If the width is odd, or the height is not a multiple of 4, treat the missing pixels past the right and bottom edges as `"0"`.

**One cell to one character.** Each raised pixel in a cell adds a weight, depending on its position:

| | left column | right column |
|---|---|---|
| row 0 (top) | 1 | 8 |
| row 1 | 2 | 16 |
| row 2 | 4 | 32 |
| row 3 (bottom) | 64 | 128 |

The character for a cell is the one at code point U+2800 plus the sum of its weights, i.e. `String.fromCodePoint(0x2800 + sum)`. A cell with no raised pixels is U+2800 (the blank Braille pattern), not a space.

**Output.** One line of characters per row of cells, joined by `"\n"` (no trailing newline).

```js
f("10\n10\n10\n10")  // "⡇"   left column raised: 1+2+4+64 = 71 = 0x47
f("01\n01\n01\n01")  // "⢸"   right column raised: 8+16+32+128 = 184 = 0xB8
f("101")             // "⠁⠁"  width 3 and height 1: padded with zeros
```

A 6x5 bitmap is 3 cells across and 2 cells down, since the second row of cells is mostly padding:

```
011111          ⢸⡿⠋
011110    →     ⠈⠀⠀
011100
011000
010000
```

Your answer is a single JavaScript function expression, such as `s=>...`. The shortest one wins.
