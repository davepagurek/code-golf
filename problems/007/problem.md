---
title: How Long Ago
tags: [strings, math]
---

Write a function `f` that takes a number of seconds (a whole number from 0 to 1,000,000,000) and returns the length of time as English text.

Split the time into years, days, hours, minutes and seconds, using the **largest units first**:

| unit | length |
|---|---|
| year | 365 days (ignore leap years) |
| day | 24 hours |
| hour | 60 minutes |
| minute | 60 seconds |
| second | 1 second |

- Take as many whole years as fit, then as many whole days as fit in what is left, and so on down to seconds.
- Leave out any unit whose count is zero.
- Write each count and its unit separated by a space. The unit is singular when the count is exactly 1 (`1 hour`) and plural otherwise (`2 hours`).
- Join the parts with `", "`, except for the last two, which are joined with `" and "`. There is no comma before `and`. A single part is written on its own.
- Zero seconds is `"now"`.

```js
f(0)         // "now"
f(1)         // "1 second"
f(120)       // "2 minutes"
f(62)        // "1 minute and 2 seconds"
f(3662)      // "1 hour, 1 minute and 2 seconds"
f(90061)     // "1 day, 1 hour, 1 minute and 1 second"
f(31536000)  // "1 year"
f(33243586)  // "1 year, 19 days, 18 hours, 19 minutes and 46 seconds"
```

Your answer is a single JavaScript function expression, such as `s=>...`. The shortest one wins.
