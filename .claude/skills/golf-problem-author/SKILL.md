---
name: golf-problem-author
description: Write new weekly code-golf problems for this repo. Picks a fresh topic, writes the statement, a reference solution and an independent second solution, generates and verifies about 20 test cases, and leaves only problem.md and cases.json for review. Use when asked to make, add or prepare problems ("make 5 problems", "write next week's problem").
---

# Writing golf problems

One problem is published per week. Players write a single JavaScript function expression (`s=>...`) and the shortest passing one wins, so a good problem has a precise spec, a few interacting rules, and a short answer that takes some cleverness to find.

## What you produce

For each problem, in `problems/NNN/` (three digits, committed):

- `problem.md`: frontmatter and the statement.
- `cases.json`: `{"cases":[{"input":[...args],"output":<json>}, ...]}`, about 20 cases.

Everything else goes in `.work/NNN/` (gitignored, never committed): `reference.js`, `alt.js`, `gen.mjs`.

**Do not commit.** Leave the two files in the working tree. The user reviews them (often with `/crit`) and commits.

## How answers are run (so the problem is fair)

- The answer is one expression that evaluates to a function, called as `f(...input)`. The `input` array in `cases.json` is the argument list: one argument is `"input":["abc"]`, two are `"input":["abc", 3]`.
- Output is compared as JSON. Object key order doesn't matter; array order does.
- Everything must be plain JSON data. **No** `NaN`, `Infinity`, `-0`, `undefined`, functions, `Date`, `BigInt`. No floating-point answers that could differ in the last digit (use integers, strings, or exact fractions as strings). Booleans, numbers, strings, arrays and objects are all fine.
- Answers run in a browser Worker with no DOM or network, and a 2 second limit per case. Players can print with `console.log` while debugging.
- Score is the UTF-8 byte length of the trimmed source. The size limit is 2048 bytes, so a winning answer should land somewhere between about 40 and 400 bytes.

## Workflow

Work through these steps for each problem. Writing several problems means doing all the steps for one, then the next, so each can be checked before you build on it.

1. **Find the number and avoid repeats.** `ls problems/` and read the `title:` and `tags:` of each `problem.md`. The new number is the highest plus one, zero-padded (`002`, `003`, ...). Pick a topic that isn't a repeat and, across a batch, vary the kind of thing: strings, arrays, math, parsing a format, grids and simulation, dates and times, encodings, state machines, games. Don't reuse a trick two problems in a row (two neighbour-counting grids, two run-length variants).

2. **Pick the right size.** Read `references/difficulty-example-pbm.md`. Aim for that level: a real format or algorithm with several small rules that interact (padding, bit order, tie-breaking, edge cases), where a clear un-golfed solution is about 25 to 40 lines. A problem a single built-in can solve (`btoa`, `toString(2)`, `Date`, `sort`) is too easy. A problem that needs a page of explanation is too hard. Some weeks can be easier, but never a one-liner for everyone.

3. **Write `problem.md`.** See the template below. Write down every rule: what happens on empty input, ties, the order of output, whether ranges are inclusive. If you can imagine two reasonable readings, say which one is right in the statement.

4. **Write the reference** in `.work/NNN/reference.js`: one function expression, clear and un-golfed, with real variable names and comments where a rule is subtle. Around 25 lines for a typical problem (the validator warns under 15); it is the readable version, not the short one. It must be deterministic and fast (well under 100 ms on every case).

5. **Write an independent second solution** in `.work/NNN/alt.js`, using a genuinely different method (a different algorithm, a regex instead of a loop, bottom-up instead of recursive, a table instead of arithmetic). A second solution that shares the first one's misreading proves nothing, so derive it from the statement, not from the reference. It can be short or golfed.

6. **Write the case generator** `.work/NNN/gen.mjs` using `tools/gen-helpers.mjs`:

   ```js
   import { rng, buildCases } from "../../tools/gen-helpers.mjs";
   const r = rng(20261217);                      // a fixed seed, so reruns give the same cases
   const inputs = [
     [""], ["a"],                                // hand-picked edge cases first
     // ...
     ...Array.from({ length: 8 }, () => [randomThing(r)]),   // then seeded random ones
   ];
   buildCases({ problem: "problems/002", reference: "reference.js", inputs });
   ```

   Outputs come from the reference, so the reference must be right. About 20 cases (the validator requires 10 to 40). Cover: the empty or minimum input, the maximum size, each rule firing alone and in combination, boundaries (off by one on both sides), ties, repeated values, and for strings, non-ASCII where it matters. Keep inputs small (most under 200 characters; the whole file under 100 KB, since every player downloads it). Make the cases catch plausible wrong solutions: think of the three most likely mistakes and make sure a case fails each.

7. **Verify.** Run `node .work/NNN/gen.mjs`, then

   ```sh
   node tools/validate-problem.mjs problems/NNN --reference .work/NNN/reference.js --alt .work/NNN/alt.js
   ```

   It checks the frontmatter and examples, that cases are valid JSON data without duplicates, that the reference passes every case and every example in the statement, that it's fast and deterministic, that trivial answers (return the first argument, return 0) don't pass, and that `alt.js` agrees on every case. Fix every `ERROR`. Read every `WARN` and fix it unless you have a reason.

   Then write three or four **plausible wrong solutions** (the usual mistakes) to files in `.work/NNN/` and run `node tools/run-cases.mjs problems/NNN .work/NNN/wrong1.js`. Each should fail at least one case. If one passes everything, add a case that catches it. Also run a golfed attempt of your own and note its length: a good problem's best answer is clearly shorter than the reference.

8. **Leave it for review.** Only `problems/NNN/problem.md` and `problems/NNN/cases.json` belong in the change. Tell the user what you made: the title, the idea in a sentence, and the length of your golfed attempt.

## `problem.md` template

````markdown
---
title: Short Title
tags: [strings, parsing]
---

One or two sentences saying what the function does and what it receives.

Rules, one per bullet or short paragraph. Define terms the first time they appear.
State ranges ("between 1 and 20 characters"), what happens at the edges, and the exact
output format (separators, trailing newlines, case).

```js
f("example")      // "expected"
f("another one")  // "expected two"
f("")             // ""
```

Your answer is a single JavaScript function expression, such as `s=>...`. The shortest one wins.
````

Rules for the statement:

- The function is always called `f` in the statement.
- Put worked examples as `f(<args as JSON>)   // <expected as JSON>`, one per line, inside a fenced block. `validate-problem` runs these against the reference, so they can't be wrong. Anything after the expected value on the same line is ignored, so you can annotate it. A picture or table that doesn't fit that shape can sit in the same block; it is skipped.
- Use 3 to 5 examples, starting simple and including an edge case.
- `tags` are lowercase words in brackets, one to three of them.
- The title is a few words and shouldn't give the trick away.
- End with the "single JavaScript function expression" line, adjusted to the argument names (`(a,b)=>...` for two arguments).
- Plain wording. Assume the reader is a smart coworker who wasn't in the room.

## Things that make a bad problem

- **Two right answers.** Ambiguous order, unspecified tie-breaking, "any valid" outputs. If several outputs are acceptable, change the task so that exactly one is.
- **A built-in does it.** Check that the obvious one-liner isn't the whole solution.
- **Trivia.** Needing a fact the statement doesn't give (leap-year rules, month lengths, a spelling) unless the statement states it.
- **Floating point, locale, time zones, `Date`, `Math.random`, sort stability quirks.** Anything that can differ between engines.
- **Huge output.** Outputs over a few KB make the test panel unreadable.
- **A giant spec.** If the rules need more than about 15 lines, cut a rule.
- **A bug in the reference.** The generator trusts it. Hand-check a few cases and every example in the statement against the rules as written, not against the code.

## Files to leave alone

`tools/` and `judge.mjs` are shared with the site. If a tool seems wrong, say so rather than editing it.
