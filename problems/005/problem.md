---
title: Spiral Matrix
tags: [arrays, grids]
---

Write a function `f` that takes a whole number `n` (from 1 to 20) and returns an `n` by `n` grid filled with the numbers 1 to `n*n` in a clockwise spiral.

Start with 1 in the top-left corner and write the numbers going **right** along the top row. When you reach the edge, or a square that is already filled, turn clockwise (right, then down, then left, then up, then right again) and carry on, until every square is filled.

The grid is a list of rows from top to bottom, and each row is a list of numbers from left to right.

```js
f(1)  // [[1]]
f(2)  // [[1,2],[4,3]]
f(3)  // [[1,2,3],[8,9,4],[7,6,5]]
f(4)  // [[1,2,3,4],[12,13,14,5],[11,16,15,6],[10,9,8,7]]
```

Written out, the answer for `f(4)` looks like this:

```
 1  2  3  4
12 13 14  5
11 16 15  6
10  9  8  7
```

Your answer is a single JavaScript function expression, such as `n=>...`. The shortest one wins.
