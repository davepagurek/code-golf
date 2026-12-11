---
title: Strike Out
tags: [simulation, games]
---

Write a function `f` that scores a game of ten-pin bowling. It takes a list with the number of pins knocked down by each roll, in order, for a complete game, and returns the total score.

A game has **10 frames**. In each frame the player gets up to two rolls to knock down 10 pins:

- **Strike:** all 10 pins on the first roll. The frame ends right away, so it uses only one roll. It scores 10 plus the pins knocked down by the **next two rolls**.
- **Spare:** all 10 pins using both rolls of the frame. It scores 10 plus the pins knocked down by the **next roll**.
- **Open frame:** fewer than 10 pins after two rolls. It scores just those pins.

The "next rolls" are simply the rolls that follow in the list, even if they belong to later frames. A strike followed by another strike therefore counts the second strike's 10 pins.

**The tenth frame** is special. If it is a strike the player rolls two more times, and if it is a spare the player rolls one more time. These extra rolls are only bonuses for the tenth frame, not frames of their own, so each pin is counted once. A tenth frame that is a strike can therefore have three rolls, as can a spare, and an open tenth frame has two.

The list is always a complete, legal game. Its length is between 12 and 21 rolls.

```js
f([0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0])                 // 0
f([9,0,9,0,9,0,9,0,9,0,9,0,9,0,9,0,9,0,9,0])                 // 90
f([5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5,5])                // 150
f([10,7,3,9,0,10,0,8,8,2,0,6,10,10,10,8,1])                  // 167
f([10,10,10,10,10,10,10,10,10,10,10,10])                      // 300
f([0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,10,10,10])             // 30
```

Your answer is a single JavaScript function expression, such as `r=>...`. The shortest one wins.
