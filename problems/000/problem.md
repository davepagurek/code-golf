---
title: Run-Length Encoding
tags: [strings]
---

Run-length encoding shortens text with repeated characters by describing each repeat once. Write a function `f` that takes a string and returns its run-length encoding.

A **run** is a block of the same character repeated in a row. For each run, in order, write the length of the run followed by the character.

- The input contains only lowercase letters `a` to `z`, and may be empty.
- A character that appears once still gets a length: `"a"` becomes `"1a"`.
- Lengths can have more than one digit: twelve `z`s in a row are written `"12z"`.
- Only characters that are next to each other make a run, so `"abab"` has four runs of length 1.
- The empty string `""` encodes to `""`.

```js
f("aaabcc")        // "3a1b2c"
f("abab")          // "1a1b1a1b"
f("zzzzzzzzzzzz")  // "12z"
f("a")             // "1a"
f("")              // ""
```

Your answer is a single JavaScript function expression, such as `s=>...`. The shortest one wins.
