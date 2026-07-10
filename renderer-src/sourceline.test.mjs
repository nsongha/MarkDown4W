// sourceline.test.mjs — pin the rendered-output shape of the data-source-line
// core rule (mirrors validate.mjs's replica of the index.html markdown-it
// config) plus unit-test the pure nearestAtOrAbove selection helper that
// backs window.scrollToSourceLine / window.topSourceLine in the browser.
//
// Run with: node sourceline.test.mjs

import MarkdownIt from "markdown-it";
import assert from "node:assert";

const md = new MarkdownIt({ html: false, linkify: true, typographer: true });
md.enable(["table", "strikethrough", "linkify"]);
md.core.ruler.push("markdown4w-source-line", (state) => {
  for (const t of state.tokens) {
    if (t.map && t.block && t.nesting !== -1) t.attrSet("data-source-line", String(t.map[0]));
  }
  return true;
});

const src = "# Title\n\npara one\n\n- item\n";
const html = md.render(src);
assert.match(html, /<h1 data-source-line="0"/);
assert.match(html, /data-source-line="2"/); // paragraph on line 2
console.log("  PASS  heading + paragraph carry data-source-line");

// list container + list item should also carry the attribute (block, opening tokens)
assert.match(html, /<ul data-source-line="4"/);
assert.match(html, /<li data-source-line="4"/);
console.log("  PASS  list + list item carry data-source-line");

// closing tokens (nesting === -1) must never get the attribute
assert.doesNotMatch(html, /<\/h1 data-source-line/);
assert.doesNotMatch(html, /<\/ul data-source-line/);
console.log("  PASS  closing tokens are not stamped");

// ---- pure selection helper ---------------------------------------------
// mirrors the logic embedded in window.scrollToSourceLine / topSourceLine:
// pick the greatest line <= n; if none qualifies (n is above every line),
// fall back to the first (smallest) line.
function nearestAtOrAbove(lines, n) {
  let best = null;
  for (const l of lines) if (l <= n && (best === null || l > best)) best = l;
  return best === null ? (lines.length ? Math.min(...lines) : 0) : best;
}
assert.equal(nearestAtOrAbove([0, 2, 4], 3), 2);
assert.equal(nearestAtOrAbove([0, 2, 4], 0), 0);
assert.equal(nearestAtOrAbove([2, 4], 1), 2); // above the first -> clamp to first
assert.equal(nearestAtOrAbove([], 5), 0); // no lines at all -> 0
console.log("  PASS  nearestAtOrAbove selection helper");

console.log("sourceline tests passed");
