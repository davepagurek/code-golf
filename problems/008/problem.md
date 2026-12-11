---
title: Rule Number
tags: [simulation, bits]
---

An **elementary cellular automaton** is a row of cells, each `0` or `1`, that changes in steps. In every step all the cells are updated **at the same time**, and a cell's new value depends only on itself and its two neighbours.

Write a function `f(rule, row, steps)` that runs the automaton and returns the final row.

- `rule` is a whole number from 0 to 255.
- `row` is a string of `"0"` and `"1"` characters, 1 to 40 long.
- `steps` is a whole number from 0 to 40. With 0 steps the row is returned unchanged.
- The row **wraps around**: the left neighbour of the first cell is the last cell, and the right neighbour of the last cell is the first. In a row of length 1, a cell is its own left and right neighbour.

**How a cell changes.** Work out `pattern = left * 4 + cell * 2 + right`, using the values of the left neighbour, the cell itself and the right neighbour. That is a number from 0 to 7, which is the three cells read as a binary number. It picks one bit of `rule`, where bit 0 is the least significant (the 1s place). That bit is the cell's new value.

For example, rule 30 is `00011110` in binary, so each pattern gives:

```
pattern   111 110 101 100 011 010 001 000
new cell   0   0   0   1   1   1   1   0
```

```js
f(90, "00100", 1)          // "01010"
f(30, "00100", 2)          // "11001"
f(30, "0000100000", 3)     // "0110111100"
f(170, "1000", 1)          // "0001"
f(204, "0110", 5)          // "0110"
f(255, "0101", 1)          // "1111"
f(1, "0", 1)               // "1"
```

Your answer is a single JavaScript function expression, such as `(r,w,s)=>...`. The shortest one wins.
