---
title: Merge Intervals
tags: [arrays, sorting]
---

Write a function `f` that takes a list of intervals and merges the ones that overlap.

Each interval is a pair `[start, end]` of whole numbers with `start <= end`. Treat it as a closed range on the number line, so it includes both of its ends and everything between them. Two intervals should be merged when they have at least one point in common, which means:

- `[1,3]` and `[2,6]` overlap, so they merge into `[1,6]`.
- `[1,4]` and `[4,5]` share the single point 4, so they merge into `[1,5]`.
- `[1,2]` and `[3,4]` leave a gap between 2 and 3, so they stay separate.

Keep merging until no two intervals in the result have a point in common. Return the result as a list of `[start, end]` pairs, sorted from the smallest `start` to the largest. The input list can be in any order, can contain repeats, can contain intervals where `start` equals `end`, and can be empty (the result is then also empty). Numbers can be negative.

```js
f([[1,3],[2,6],[8,10],[15,18]])  // [[1,6],[8,10],[15,18]]
f([[1,4],[4,5]])                 // [[1,5]]
f([[1,2],[3,4]])                 // [[1,2],[3,4]]
f([[5,6],[1,10]])                // [[1,10]]
f([])                            // []
```

Your answer is a single JavaScript function expression, such as `a=>...`. The shortest one wins.
