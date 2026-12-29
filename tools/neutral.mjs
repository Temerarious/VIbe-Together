// Keeps the title this is made for, its people and its places out of what we publish: the parts we build from other
// projects' sources name them in comments, settings notes and labels. The words are in base64 here because this
// repository does not print them.
//   node tools/neutral.mjs fix <file or folder>...    rewords text files in place
//   node tools/neutral.mjs check <file or folder>...  lists text files that still name them; fails if there are any
import fs from "node:fs";
import path from "node:path";

const RULES = JSON.parse(Buffer.from([
  "W1siKGh0dHBzPzovLyg/Ond3d1xcLik/Z2l0aHViXFwuY29tL1tcXHcuLV0rKS9bXFx3Li1dKig/Omd0YXxsZW9uaWRhfHNj",
  "YXJsZXR0KVtcXHcuLy1dKiIsImdpIiwiJDEiXSxbIkdyYW5kIFRoZWZ0IEF1dG8gYW5kIFJvY2tzdGFyIEdhbWVzIGFyZSB0",
  "cmFkZW1hcmtzLio/KD89XFxyP1xcblxccj9cXG58JCkiLCJncyIsIkFsbCB0cmFkZW1hcmtzIGJlbG9uZyB0byB0aGVpciBv",
  "d25lcnMuIl0sWyJvdGhlciBSb2Nrc3RhciBHYW1lcyIsImciLCJvdGhlciBwdWJsaXNoZXIiXSxbIlJvY2tzdGFyIEdhbWVz",
  "IGFydHdvcmsiLCJnIiwicHVibGlzaGVyIGFydHdvcmsiXSxbIlJvY2tzdGFyIEdhbWVzIiwiZyIsInRoZSBwdWJsaXNoZXIi",
  "XSxbIlxcYnRoZSBHVEEgVkkgTmF0aXZlREJcXGIiLCJnIiwidGhlIE5hdGl2ZURCIl0sWyJcXGJHVEEgVkkgTmF0aXZlREJc",
  "XGIiLCJnIiwiTmF0aXZlREIiXSxbIlxcYkdUQSBWSSBpcyBhIHRyYWRlbWFya1xcYiIsImciLCJUaGUgdGl0bGUgaXMgYSB0",
  "cmFkZW1hcmsiXSxbIkdyYW5kIFRoZWZ0IEF1dG8oPzogVkl8IDYpP3xcXGJHVEEgVklcXGJ8XFxiR1RBID82XFxiIiwiZyIs",
  "InRoZSBnYW1lIl0sWyJHcmFuZCBUaGVmdCBBdXRvIFZ8XFxiR1RBIFZcXGIiLCJnIiwiYW4gb2xkZXIgdGl0bGUiXSxbIlxc",
  "YkdUQSBPbmxpbmVcXGIiLCJnIiwib25saW5lIHBsYXkiXSxbIlxcYkdUQVZJLSIsImciLCJHYW1lLSJdLFsiXFxiR1RBXFxi",
  "IiwiZyIsInRoZSBzZXJpZXMiXSxbIlxcYmd0YTYtIiwiZyIsImdhbWUtIl0sWyJnYW1lX3NjYXJsZXR0X21hc3RlclxcLmV4",
  "ZSIsImciLCJ0aGUgZ2FtZSdzIHByb2dyYW0iXSxbIkpBU09OIERVVkFMIiwiZyIsIkxFQUQgTkFNRSJdLFsiXFxiSmFzb25c",
  "XGIiLCJnIiwiTWFsZSBsZWFkIl0sWyJcXGJMdWNpYVxcYiIsImciLCJGZW1hbGUgbGVhZCJdLFsiXFxiVmljZSBDaXR5IExl",
  "b25pZGFcXGIiLCJnIiwiQ2l0eSJdLFsiXFxiVmljZSBDaXR5ICIsImciLCIiXSxbIlxcYlZpY2UgQ2l0eVxcYiIsImciLCJD",
  "aXR5Il0sWyJcXGJMZW9uaWRhIFN0YXRlXFxiIiwiZyIsIlN0YXRlIl0sWyJcXGJMZW9uaWRhXFxiIiwiZyIsIlN0YXRlIl1d",
].join(""), "base64").toString()).map(([p, f, to]) => [new RegExp(p, f), to]);
const NAMES = new RegExp(Buffer.from("Z3JhbmQgP3RoZWZ0fFxiZ3RhKD8hW2Etel0pfGd0YSA/KD86Nnx2aSl8XGJqYXNvbnxcYmx1Y2lhfHZpY2UgP2NpdHl8bGVvbmlkYSg/IW0pfHNjYXJsZXR0fHJvY2tzdGFy", "base64").toString(), "gi");
const TEXT = /\.(md|txt|ini|tsv|json|luau?|inc|h|hpp|cpp|c|rs|toml|mjs|ps1|yml|patch|lock)$|^(LICENSE|NOTICE|COPYING)$/i;
const SKIP = new Set([".git", "target", "dist", "work", "node_modules"]);

const files = (p) => fs.statSync(p).isDirectory()
  ? fs.readdirSync(p).filter((n) => !SKIP.has(n)).flatMap((n) => files(path.join(p, n)))
  : TEXT.test(path.basename(p)) ? [p] : [];

const [mode, ...paths] = process.argv.slice(2);
if (!["fix", "check"].includes(mode) || !paths.length) throw new Error("neutral.mjs fix|check <path>...");
let left = 0;
for (const f of paths.flatMap(files)) {
  const was = fs.readFileSync(f, "latin1"); // bytes in, bytes out
  if (mode === "fix") {
    const now = RULES.reduce((s, [re, to]) => s.replace(re, to), was);
    if (now !== was) fs.writeFileSync(f, now, "latin1");
  } else {
    const n = (was.match(NAMES) || []).length;
    if (n) left++, console.log(`${f}: ${n}`);
  }
}
if (left) process.exit(1);
