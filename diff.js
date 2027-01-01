// Text helpers for showing solutions and how they changed. No DOM in here, so Node can test it.

// Code on a single line, for display only: each line break, with any indentation around it, becomes one space.
export function oneLine(code) {
  return code.replace(/\s*[\r\n\u2028\u2029]\s*/g, " ").trim();
}

// Unchanged runs shorter than this between two changes count as changed. Otherwise two quite different
// solutions share a stray character here and there, and the highlighting turns to confetti.
const MIN_SAME = 3;

// Character diff (longest common subsequence). -> { before, after }, each a list of { text, changed }
// that joins back up to the string it came from.
export function diffChars(before, after) {
  const a = Array.from(before);
  const b = Array.from(after);
  let start = 0;
  while (start < a.length && start < b.length && a[start] === b[start]) start++;
  let endA = a.length;
  let endB = b.length;
  while (endA > start && endB > start && a[endA - 1] === b[endB - 1]) endA--, endB--;

  // lcs[i * width + j] = length of the longest common subsequence of a[start+i..endA] and b[start+j..endB]
  const rows = endA - start;
  const cols = endB - start;
  const width = cols + 1;
  const lcs = new Uint16Array((rows + 1) * width);
  for (let i = rows - 1; i >= 0; i--) {
    for (let j = cols - 1; j >= 0; j--) {
      lcs[i * width + j] = a[start + i] === b[start + j]
        ? lcs[(i + 1) * width + j + 1] + 1
        : Math.max(lcs[(i + 1) * width + j], lcs[i * width + j + 1]);
    }
  }

  // Runs of matching characters as [index in a, index in b, length].
  const runs = [];
  for (let i = 0, j = 0; i < rows && j < cols; ) {
    if (a[start + i] === b[start + j]) {
      const last = runs[runs.length - 1];
      if (last && last[0] + last[2] === start + i && last[1] + last[2] === start + j) last[2]++;
      else runs.push([start + i, start + j, 1]);
      i++, j++;
    } else if (lcs[(i + 1) * width + j] >= lcs[i * width + j + 1]) i++;
    else j++;
  }
  const same = [[0, 0, start], ...runs.filter((run) => run[2] >= MIN_SAME), [endA, endB, a.length - endA]];

  const parts = (chars, side) => {
    const out = [];
    const push = (from, to, changed) => {
      if (from === to) return;
      const text = chars.slice(from, to).join("");
      const last = out[out.length - 1];
      if (last && last.changed === changed) last.text += text;
      else out.push({ text, changed });
    };
    let at = 0;
    for (const run of same) {
      push(at, run[side], true);
      push(run[side], run[side] + run[2], false);
      at = run[side] + run[2];
    }
    return out;
  };
  return { before: parts(a, 0), after: parts(b, 1) };
}
