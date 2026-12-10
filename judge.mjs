// Engine-neutral pieces of judging, shared by the browser (a Worker inside a
// sandboxed iframe) and by tools/run-cases.mjs (Node `vm`). Neither the
// isolation nor the timeout lives here; each runner supplies its own.
//
// A submission is a single JS expression that evaluates to a function, e.g. `x=>x*2`.

export const DEFAULT_LIMITS = {
  timeoutMs: 2000, // per test case
};

// Score of a submission: UTF-8 bytes of the trimmed source.
export const byteLength = (src) => new TextEncoder().encode(src.trim()).length;

// JSON with sorted object keys, so {a:1,b:2} equals {b:2,a:1}.
export function canonical(value) {
  if (Array.isArray(value)) return "[" + value.map(canonical).join(",") + "]";
  if (value && typeof value === "object") {
    return (
      "{" +
      Object.keys(value)
        .sort()
        .map((k) => JSON.stringify(k) + ":" + canonical(value[k]))
        .join(",") +
      "}"
    );
  }
  return JSON.stringify(value);
}

// The program a runner evaluates, in a fresh global scope, for one test case.
// Inputs and outputs cross the boundary as JSON strings, so only plain data
// moves between the runner and the submission. The newline before `)` keeps a
// trailing `// comment` in the submission from swallowing it.
export function callSource(src, input) {
  const args = JSON.stringify(JSON.stringify(input));
  return `JSON.stringify((${src}\n)(...JSON.parse(${args})))`;
}

// Turns what callSource evaluated to into a result.
// -> { ok, actual } or { ok: false, error }
export function checkOutput(json, expected) {
  if (typeof json !== "string") {
    return { ok: false, error: "Returned undefined (or a value JSON can't represent)" };
  }
  const actual = JSON.parse(json);
  return { ok: canonical(actual) === canonical(expected), actual };
}
