---
title: Say The Number
tags: [strings, numbers]
---

Write a function `f` that takes a whole number from 0 to 999,999 and returns it written out in English words.

The words you need:

| numbers | words |
|---|---|
| 0 to 19 | `zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen` |
| tens | `twenty thirty forty fifty sixty seventy eighty ninety` |
| bigger | `hundred`, `thousand` |

Rules:

- Numbers from 21 to 99 that are not a multiple of ten join the tens word and the ones word with a **hyphen**: `twenty-one`, `ninety-nine`. Multiples of ten are just the tens word: `forty`.
- A hundreds digit is written as `<digit> hundred`: `three hundred`. If something follows it, a single space and the rest come next: `three hundred seven`. There is **no `and`** anywhere.
- A number of 1,000 or more is written as the words for the thousands part, then `thousand`, then, if anything is left over, a space and the words for the last three digits. The thousands part is itself written by the rules above, so 100,000 is `one hundred thousand`.
- Parts that are zero are left out: 1,000 is `one thousand`, not `one thousand zero`. Only the number 0 itself is `zero`.
- Everything is lower case, and words are separated by single spaces (except for the hyphens).

```js
f(0)       // "zero"
f(13)      // "thirteen"
f(40)      // "forty"
f(21)      // "twenty-one"
f(110)     // "one hundred ten"
f(1000)    // "one thousand"
f(100000)  // "one hundred thousand"
f(123456)  // "one hundred twenty-three thousand four hundred fifty-six"
f(999999)  // "nine hundred ninety-nine thousand nine hundred ninety-nine"
```

Your answer is a single JavaScript function expression, such as `n=>...`. The shortest one wins.
