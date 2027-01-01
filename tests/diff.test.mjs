// Run with: node --test tests/diff.test.mjs
import assert from "node:assert/strict";
import test from "node:test";
import { diffChars, oneLine } from "../diff.js";

const join = (parts) => parts.map((p) => p.text).join("");
const show = (parts) => parts.map((p) => (p.changed ? `[${p.text}]` : p.text)).join("");

test("oneLine replaces line breaks and indentation with a space and leaves the rest alone", () => {
  assert.equal(oneLine("x => {\n  return  x;\r\n\n}\n"), "x => { return  x; }");
  assert.equal(oneLine("s=>s+'\\n'"), "s=>s+'\\n'");
});

test("diffChars marks what was removed and added", () => {
  const d = diffChars("s=>s.replace(/a/g,(m,c)=>m.length+c)", "s=>s.replace(/a/g,m=>m.length+m[0])");
  assert.equal(show(d.before), "s=>s.replace(/a/g,[(m,c)]=>m.length+[c])");
  assert.equal(show(d.after), "s=>s.replace(/a/g,[m]=>m.length+[m[0]])");
});

test("diffChars handles pure inserts, pure deletes, empty and equal strings", () => {
  assert.deepEqual(diffChars("abc", "abXc"), { before: [{ text: "abc", changed: false }], after: [{ text: "ab", changed: false }, { text: "X", changed: true }, { text: "c", changed: false }] });
  assert.equal(show(diffChars("abXc", "abc").before), "ab[X]c");
  assert.deepEqual(diffChars("", "a"), { before: [], after: [{ text: "a", changed: true }] });
  assert.deepEqual(diffChars("aa", "a"), { before: [{ text: "a", changed: false }, { text: "a", changed: true }], after: [{ text: "a", changed: false }] });
  assert.equal(show(diffChars("same", "same").after), "same");
});

test("diffChars ignores stray matches and always keeps the full text", () => {
  assert.equal(show(diffChars("(1a2b3)", "(xaybz)").after), "([xaybz])");
  for (const [a, b] of [["let r='';for(;;)r+=1", "n=>n?f(n/10):''"], ["'😀a'", "'😁a'"], ["x".repeat(2048), "yx".repeat(1000)]]) {
    const d = diffChars(a, b);
    assert.equal(join(d.before), a);
    assert.equal(join(d.after), b);
  }
  assert.equal(show(diffChars("'😀a'", "'😁a'").after), "'[😁]a'");
});
