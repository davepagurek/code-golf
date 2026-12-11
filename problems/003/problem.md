---
title: Island Count
tags: [grids, search]
---

A map is a list of rows, each a string of `"1"` (land) and `"0"` (water). Write a function `f` that takes a map and returns how many islands it has.

An **island** is a group of land squares that are connected through their sides: two land squares belong to the same island if you can walk from one to the other moving up, down, left or right over land only. Squares that touch only at a corner are **not** connected.

- All rows have the same length. A map has between 1 and 12 rows and between 1 and 12 columns.
- A map with no land has 0 islands.
- Water inside an island, or a lake in the middle of a ring of land, doesn't matter. A ring of land is still one island.

```js
f(["11000","11000","00100","00011"])  // 3
f(["101","010","101"])                // 5
f(["111","101","111"])                // 1
f(["1"])                              // 1
f(["000"])                            // 0
```

Your answer is a single JavaScript function expression, such as `m=>...`. The shortest one wins.
