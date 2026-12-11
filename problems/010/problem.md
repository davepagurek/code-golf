---
title: Next Generation
tags: [grids, simulation]
---

In Conway's Game of Life, a grid of cells, each **alive** (`#`) or **dead** (`.`), changes from one generation to the next. Write a function `f` that takes a grid and returns the grid one generation later.

A grid is a list of rows, each a string of `"#"` and `"."`. All rows have the same length, and a grid has between 1 and 12 rows and between 1 and 12 columns.

Every cell looks at its **eight neighbours**: the cells above, below, left and right of it, and the four diagonal ones. All cells change at the same time, using the old grid:

- A live cell with **2 or 3** live neighbours stays alive. With fewer it dies (too lonely), and with more it dies (too crowded).
- A dead cell with **exactly 3** live neighbours comes to life.
- Every other cell is dead in the next generation.

The grid does **not** wrap around. The space outside the grid is always dead, so a cell on an edge or in a corner just has fewer neighbours. The returned grid is always the same size as the one that was given.

```js
f([".....","..#..","..#..","..#..","....."])  // [".....",".....",".###.",".....","....."]
f(["....",".##.",".##.","...."])              // ["....",".##.",".##.","...."]
f([".#.","..#","###"])                         // ["...","#.#",".##"]
f(["###"])                                     // [".#."]
f(["#"])                                       // ["."]
```

Your answer is a single JavaScript function expression, such as `g=>...`. The shortest one wins.
