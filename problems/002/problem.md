---
title: Roman Numerals
tags: [strings, math]
---

Write a function `f` that takes a whole number from 1 to 3999 and returns it written in Roman numerals.

The symbols are `I`=1, `V`=5, `X`=10, `L`=50, `C`=100, `D`=500 and `M`=1000. Write them from largest to smallest and add them up, with one twist: a smaller symbol written directly before a larger one is subtracted, but only in these six pairs:

| pair | value |
|---|---|
| `IV` | 4 |
| `IX` | 9 |
| `XL` | 40 |
| `XC` | 90 |
| `CD` | 400 |
| `CM` | 900 |

- A symbol is never written more than three times in a row, which is why 4 is `IV` and not `IIII`.
- Work out each place value (thousands, hundreds, tens, ones) on its own, from left to right. 1994 is `M` + `CM` + `XC` + `IV`.
- Use capital letters only.

```js
f(1)     // "I"
f(4)     // "IV"
f(58)    // "LVIII"
f(1994)  // "MCMXCIV"
f(3999)  // "MMMCMXCIX"
```

Your answer is a single JavaScript function expression, such as `n=>...`. The shortest one wins.
