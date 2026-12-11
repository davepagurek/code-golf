---
title: Word Wrap
tags: [strings, text]
---

Write a function `f(text, width)` that breaks a line of text into lines that are at most `width` characters long, without ever splitting a word.

- `text` is made of words separated by **single spaces**. It has no space at the start or the end, and it can be empty. A word is any run of characters other than a space (so `"it's"`, `"end."` and `"re-use"` are each one word).
- `width` is a whole number from 1 to 80. No word is longer than `width`, so every word fits on a line by itself.
- Work through the words in order. Put each word on the current line if it fits: the line's length, counting the single space put between words, must stay at most `width`. If it doesn't fit, start a new line with that word. This is the greedy rule: always fit as many words on a line as you can.
- Each line is its words joined by single spaces. Lines never start or end with a space.
- Return the lines as a list, in order. An empty `text` gives an empty list.

```js
f("the quick brown fox", 9)   // ["the quick","brown fox"]
f("the quick brown fox", 8)   // ["the","quick","brown","fox"]
f("the quick brown fox", 30)  // ["the quick brown fox"]
f("a b c d e", 3)             // ["a b","c d","e"]
f("unbelievable", 12)         // ["unbelievable"]
f("", 5)                      // []
```

Your answer is a single JavaScript function expression, such as `(t,w)=>...`. The shortest one wins.
