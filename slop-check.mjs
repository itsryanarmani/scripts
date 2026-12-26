// slop-check: name the needless code that a branch adds, before the pull request opens.
//
// It reads the commits on a branch, not the working tree, and it judges added lines
// only. Old code never fails a new change. The known ways it can go wrong are
// listed in slop-check.md, and slop-check.test.sh has one case for each.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const CODE = /\.([cm]?[jt]sx?|py|go|rs|swift|kt|java|rb|sh|css|scss)$/;
// Other files that can name code: config, workflows, markup.
const TEXT = /\.(json|jsonc|ya?ml|toml|html|vue|svelte|astro|md|mdx|plist|gradle|tf|rules|env\.example)$|(^|\/)(Dockerfile|Makefile|\.[^/]*rc)$/;
const JS = /\.[cm]?[jt]sx?$/;
const SKIP = /(^|\/)(node_modules|vendor|dist|build|out|generated|__generated__|migrations|__snapshots__|fixtures|third_party)\/|\.(generated|gen|min|d)\.[^/]+$|\.pb\.\w+$|(^|\/)(worker-configuration|routeTree\.gen)/;
const TEST = /\.(test|spec|e2e|proof|fixture)s?\.[^/]+$|(^|\/)(e2e|tests?|__tests__|testing)\//;
// A runner finds these by pattern, so nothing names them.
const RUN_BY_GLOB = /\.(test|spec)\.[^/]+$|(^|\/)test_[^/]+\.py$|_test\.(go|py)$/;
// Settings that look alike are data, not logic.
const SETTINGS = /\.config\.[^/]+$|(^|\/)(theme|tokens|messages|locales?)(\/|\.)/;
const CODE_PATHS = CODE.source.match(/py|go|rs|swift|kt|java|rb|sh|css|scss/g).concat('js', 'jsx', 'ts', 'tsx', 'mjs', 'cjs', 'mts', 'cts').map((e) => `*.${e}`);
const BLOCK = 15;
// Names that a framework reads by convention, so no import exists.
const BY_NAME = new Set(('default GET POST PUT PATCH DELETE HEAD OPTIONS metadata viewport generateMetadata generateViewport generateStaticParams '
  + 'config middleware proxy loader action meta links headers handler fetch scheduled queue email runtime dynamic revalidate dynamicParams fetchCache '
  + 'onRequestGet onRequestPost onRequestPut onRequestPatch onRequestDelete onRequestHead onRequestOptions getServerSideProps getStaticProps '
  + 'getStaticPaths getInitialProps prerender ErrorBoundary HydrateFallback clientLoader clientAction shouldRevalidate generateSitemaps '
  + 'generateImageMetadata unstable_settings load actions ssr csr entries '
  + 'preferredRegion maxDuration Route register onRequest onRequestError instrumentation alt size contentType').split(' '));

function git(repo, args, input) {
  return execFileSync('git', ['-C', repo, ...args], { encoding: 'utf8', input, maxBuffer: 1 << 30, stdio: ['pipe', 'pipe', 'pipe'] });
}

// Added line numbers per file, at HEAD. Renames keep their history, so moved code is not new.
function addedLines(repo, base, head) {
  const out = git(repo, ['-c', 'core.quotePath=false', 'diff', '-U0', '--no-color', '--no-ext-diff', '--no-textconv', '--text', '--no-relative',
    '--inter-hunk-context=0', '--src-prefix=a/', '--dst-prefix=b/', '-M40%', base, head, '--', ...CODE_PATHS]);
  const files = new Map();
  let file = null;
  let isNew = false;
  for (const line of out.split('\n')) {
    if (line.startsWith('diff --git ')) { file = null; isNew = false; }
    else if (line.startsWith('new file mode')) isNew = true;
    else if (file === null && line.startsWith('+++ b/')) {
      file = line.slice(6).replace(/\t$/, '');
      files.set(file, { isNew, lines: new Set() });
    } else if (file !== null) {
      const m = /^@@ -\S+ \+(\d+)(?:,(\d+))? @@/.exec(line);
      if (m) files.get(file).seen = true;
      if (m) for (let i = 0, n = m[2] === undefined ? 1 : Number(m[2]); i < n; i++) files.get(file).lines.add(Number(m[1]) + i);
    }
  }
  return files;
}

// Read many files at HEAD with one process.
function readAll(repo, names, head) {
  const out = new Map();
  if (!names.length) return out;
  const buf = execFileSync('git', ['-C', repo, 'cat-file', '--batch'], { input: names.map((n) => `${head}:${n}`).join('\n') + '\n', maxBuffer: 1 << 30 });
  let at = 0;
  for (const name of names) {
    const end = buf.indexOf(10, at);
    const head = buf.toString('utf8', at, end).split(' ');
    at = end + 1;
    if (head[1] !== 'blob') continue;
    const size = Number(head[2]);
    out.set(name, buf.toString('utf8', at, at + size));
    at += size + 1;
  }
  return out;
}

// Lines that carry meaning: no blanks, brackets, comments, imports or lone attributes.
function significant(text) {
  const rows = [];
  text.split('\n').forEach((raw, i) => {
    const s = raw.trim().replace(/\s+/g, ' ');
    if (s.length < 4 || !/[A-Za-z0-9]{2}/.test(s)) return;
    if (/^(\/\/|\/\*|\*|#(?!\[)|<!--|import\b|from\b|use |package |export \* |export \{|\} from )/.test(s)) return;
    rows.push({ s, line: i + 1 });
  });
  return rows;
}

function copies(texts, added) {
  const wanted = new Map();
  const rows = new Map();
  for (const [file, text] of texts) rows.set(file, significant(text));
  const key = (r, i) => { let k = ''; for (let j = i; j < i + BLOCK; j++) k += r[j].s + '\n'; return k; };
  for (const [file, info] of added) {
    const r = rows.get(file);
    if (!r || SETTINGS.test(file)) continue;
    for (let i = 0; i + BLOCK <= r.length; i++) {
      let fresh = true;
      for (let j = i; j < i + BLOCK && fresh; j++) fresh = info.lines.has(r[j].line);
      if (!fresh) continue;
      const k = key(r, i);
      if (new Set(k.split('\n')).size < BLOCK * 0.6) continue; // a table of near-equal rows
      if (!wanted.has(k)) wanted.set(k, []);
      wanted.get(k).push({ file, i });
    }
  }
  const first = new Set([...wanted.keys()].map((k) => k.slice(0, k.indexOf('\n'))));
  const hits = new Map();
  for (const [file, r] of rows) {
    for (let i = 0; i + BLOCK <= r.length; i++) {
      if (!first.has(r[i].s)) continue;
      for (const w of wanted.get(key(r, i)) ?? []) {
        if (w.file === file && Math.abs(w.i - i) < BLOCK) continue;
        // Two new copies: report the later one only, or both get blamed.
        if (added.has(file) && (file > w.file || (file === w.file && i > w.i)) && added.get(file).lines.has(r[i].line)) continue;
        const id = `${w.file}\n${file}\n${w.i - i}`;
        const h = hits.get(id) ?? { file: w.file, other: file, from: w.i, to: w.i, oline: r[i].line };
        h.from = Math.min(h.from, w.i); h.to = Math.max(h.to, w.i); h.oline = Math.min(h.oline, r[i].line);
        hits.set(id, h);
      }
    }
  }
  const best = new Map();
  for (const h of hits.values()) {
    const n = h.to - h.from + BLOCK;
    const line = rows.get(h.file)[h.from].line;
    const k = `${h.file}:${line}`;
    if (!best.has(k) || best.get(k).n < n) best.set(k, { n, file: h.file, line, rule: 'copied-block', text: `${n} lines are the same as ${h.other}:${h.oline}. Share one version.` });
  }
  // One finding per file pair region: drop a block that starts inside a bigger one.
  const list = [...best.values()].sort((a, b) => b.n - a.n);
  return list.filter((f, i) => !list.slice(0, i).some((g) => g.file === f.file && f.line >= g.line && f.line <= g.line + g.n * 2));
}

// Which files at HEAD hold each name. One pass over the text files, for all names.
function usersOf(texts, names, word) {
  const users = new Map(names.map((n) => [n, new Set()]));
  if (!names.length) return users;
  for (const [file, text] of texts) {
    if (word) for (const m of text.matchAll(/[A-Za-z_$][\w$]*/g)) users.get(m[0])?.add(file);
    else for (const n of names) if (text.includes(n)) users.get(n).add(file);
  }
  return users;
}

// A package that outsiders install can export a name with no user in this repo.
function published(repo, file, cache, head) {
  for (let d = path.posix.dirname(file); ; d = path.posix.dirname(d)) {
    if (!cache.has(d)) {
      let v = null;
      try { v = JSON.parse(git(repo, ['show', `${head}:${d === '.' ? '' : d + '/'}package.json`])).private !== true; } catch { /* no package here */ }
      cache.set(d, v);
    }
    if (cache.get(d) !== null) return cache.get(d);
    if (d === '.') return false;
  }
}

function unusedExports(repo, texts, added, all, head) {
  const names = [];
  const cache = new Map();
  for (const [file, info] of added) {
    const text = texts.get(file);
    // A schema tool reads every export of a schema folder.
    if (!text || !JS.test(file) || TEST.test(file) || /\.stories\./.test(file) || /(^|\/)schema(\/|\.)/.test(file)) continue;
    text.split('\n').forEach((l, i) => {
      if (!info.lines.has(i + 1)) return;
      const m = /^export (?:async )?(?:function\*?|const|let|class) ([A-Za-z_$][\w$]*)/.exec(l);
      if (!m || BY_NAME.has(m[1])) return;
      const inside = text.split(new RegExp(`(?<![\\w$])${m[1].replace(/\$/g, '\\$')}(?![\\w$])`)).length - 1;
      if (inside > 1 || published(repo, file, cache, head)) return;
      names.push({ file, line: i + 1, name: m[1] });
    });
  }
  const users = usersOf(all, [...new Set(names.map((n) => n.name))], true);
  return names.flatMap(({ file, line, name }) => {
    const by = [...users.get(name)].filter((f) => f !== file && !/\.(md|mdx|txt)$/.test(f));
    if (!by.length) return [{ file, line, rule: 'unused-export', text: `Nothing uses ${name}. Remove it, or add its caller in this change.` }];
    // A reset helper exists for tests on purpose.
    if (/^(_|reset|clear)|ForTests?$/i.test(name) || !by.every((f) => TEST.test(f))) return [];
    return [{ file, line, rule: 'unused-export', text: `Only tests use ${name}. Remove both, or add its caller in this change.` }];
  });
}

function oneOffFiles(added, all) {
  const files = [];
  for (const [file, info] of added) {
    const name = path.posix.basename(file);
    if (!info.isNew || !CODE.test(file) || SKIP.test(file) || RUN_BY_GLOB.test(file)) continue;
    // Only scripts: Go, Swift and Rust never name a file to use it.
    if (!/\.(sh|py|rb|[cm]?[jt]s)$/.test(name)) continue;
    if (!(/(^|\/)scripts\//.test(file) || /(^|[-_.])(proof|probe|repro|scratch|tmp|oneoff|one-off)([-_.]|$)/.test(name))) continue;
    if (/^(index|main|mod|conftest|vite|vitest|playwright|next|eslint|tailwind|postcss)\b[^-]*\.(config\.)?[^.]+$/.test(name)) continue;
    files.push({ file, stem: name.replace(/\.[^.]+$/, '') });
  }
  const users = usersOf(all, [...new Set(files.map((f) => f.stem))], false);
  return files.filter(({ file, stem }) => ![...users.get(stem)].some((f) => f !== file))
    .map(({ file }) => ({ file, line: 1, rule: 'one-off-file', text: 'No script, workflow, import or doc names this file. Wire it in, or leave it out of the commit.' }));
}

// End line of the call that opens at `start`, by bracket depth with strings skipped.
function callBody(lines, start) {
  const text = lines.slice(start, start + 400).join('\n');
  let depth = 0;
  let quote = null;
  for (let i = text.indexOf('('); i >= 0 && i < text.length; i++) {
    const c = text[i];
    if (quote) { if (c === '\\') i++; else if (c === quote) quote = null; continue; }
    if (c === '"' || c === "'" || c === '`') { quote = c; continue; }
    if (c === '/' && text[i + 1] !== '/' && /[*(\\[]|[(,=:&|!?]\s*$/.test(text[i + 1] + text.slice(Math.max(0, i - 3), i))) return null; // a comment block or a regex
    if (c === '/' && text[i + 1] === '/') { i = text.indexOf('\n', i); if (i < 0) return null; continue; }
    if (c === '(') depth++;
    else if (c === ')' && --depth === 0) return text.slice(0, i + 1);
  }
  return null; // not parsed: say nothing
}

function weakTests(texts, added) {
  const out = [];
  for (const [file, info] of added) {
    const text = texts.get(file);
    if (!text || !JS.test(file)) continue;
    const lines = text.split('\n');
    // A helper in this file, or one from a helper module, can hold the assertion.
    const helpers = [...text.matchAll(/(?:function\*?|const|let)\s+([\w$]+)\s*(?:=\s*(?:async\s*)?(?:\(|function|[\w$]+\s*=>)|\()/g)].map((m) => m[1]);
    for (const m of text.matchAll(/import\s*(?:type\s*)?\{([^}]*)\}\s*from\s*['"][^'"]*(?:helper|fixture|assert|support|util|harness|testing|e2e|lib)[^'"]*['"]/gi)) helpers.push(...m[1].split(',').map((n) => n.trim().split(/\s+as\s+/).pop()));
    const calls = (body) => helpers.some((h) => h && new RegExp(`(?<![\\w$.])${h.replace(/\$/g, '\\$')}\\s*\\(`).test(body));
    // Blank out comments and strings, but keep every offset, so only code can match.
    const code = text.replace(/\/\*[\s\S]*?\*\/|\/\/[^\n]*|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`(?:\\.|(?=(\$\{(?:[^{}`]|\{[^{}`]*\})*\}|[^`\\]))\1)*`/g, (t) => t.replace(/[^\n]/g, t[0] === '/' ? '/' : '"'));
    if (!TEST.test(file)) for (const m of code.matchAll(/\bcatch\s*(?:\([^()]*\))?\s*\{\s*\}|\.catch\(\s*(?:async\s*)?(?:\([^()]*\)|\w+|function\s*\([^()]*\))\s*(?:=>)?\s*\{\s*\}\s*\)/g)) {
      const line = text.slice(0, m.index).split('\n').length;
      if (!info.lines.has(line)) continue;
      out.push({ file, line, rule: 'empty-catch', text: 'This hides every error. Handle it, or say why it is safe in a comment inside the braces.' });
    }
    lines.forEach((l, i) => {
      if (!info.lines.has(i + 1)) return;
      const same = /expect\(\s*(true|false|1|0|null|undefined|"[^"]*"|'[^']*')\s*\)\.(?:toBe|toEqual|toStrictEqual)\(\s*\1\s*\)/.exec(l);
      if (same) out.push({ file, line: i + 1, rule: 'test-cannot-fail', text: `${same[0]} is always true. Check the real result.` });
      if (!TEST.test(file) || !/^\s*(?:it|test)\(\s*["'`]/.test(l)) return;
      const body = callBody(lines, i);
      const inner = body?.slice(body.search(/=>|function/));
      if (body && /=>|function/.test(body) && !calls(inner) && !/expect|assert|should|throw|verify|check|fail|prove|ensure|must|waitFor|\bt\.\w+\(/i.test(inner)) {
        out.push({ file, line: i + 1, rule: 'test-cannot-fail', text: 'This test checks nothing, so it passes for any result. Add an assertion or remove it.' });
      }
    });
  }
  return out;
}

export function check({ repo, base = 'origin/main', head = 'HEAD', body = '' }) {
  repo = git(repo, ['rev-parse', '--show-toplevel']).trim();
  const mergeBase = git(repo, ['merge-base', base, head]).trim();
  const all = addedLines(repo, mergeBase, head);
  // A changed file that the diff reader did not see was not measured. Say so.
  const status = git(repo, ['diff', '--name-status', '-z', '--no-relative', '--no-ext-diff', '-M40%', '--diff-filter=AMR', mergeBase, head, '--', ...CODE_PATHS]).split('\0');
  const unseen = [];
  while (status.length > 1) {
    const kind = status.shift();
    if (kind[0] === 'R') status.shift(); // the old name
    const file = status.shift();
    // A pure rename, a mode change and an empty file have no hunk.
    if (kind !== 'R100' && !all.get(file)?.seen) unseen.push(file);
  }
  const hidden = unseen.filter((f) => git(repo, ['diff', '--numstat', '--text', '--no-relative', '-M40%', mergeBase, head, '--', `:(top,literal)${f}`])
    .split('\n').some((l) => l && !l.startsWith('0\t0\t')));
  if (hidden.length) throw new Error(`cannot read the diff of ${JSON.stringify(hidden[0])}`);
  const added = new Map([...all].filter(([f, i]) => CODE.test(f) && !SKIP.test(f) && i.lines.size));
  // Rows are "mode type sha size<TAB>path". A big data file cannot be the only user of a name.
  const names = git(repo, ['ls-tree', '-r', '-l', '-z', head]).split('\0').filter(Boolean)
    .map((r) => ({ f: r.slice(r.indexOf('\t') + 1), n: Number(r.slice(0, r.indexOf('\t')).split(/ +/)[3]) }))
    .filter(({ f, n }) => n < 1e6 && !/(^|\/)node_modules\//.test(f) && (CODE.test(f) || TEXT.test(f))).map(({ f }) => f);
  const every = added.size ? readAll(repo, names, head) : new Map();
  const texts = new Map([...every].filter(([f]) => CODE.test(f) && !SKIP.test(f)));
  const found = [...copies(texts, added), ...unusedExports(repo, texts, added, every, head), ...oneOffFiles(added, every), ...weakTests(texts, added)];
  const ok = new Map();
  const prose = body.replace(/\r/g, '').replace(/^ {0,3}(```|~~~)[^`\n]*\n[\s\S]*?^ {0,3}\1/gm, ''); // an example is not a statement
  for (const m of prose.matchAll(/^[ \t]*[-*]?[ \t]*Slop-ok:[ \t]*(?:`([^`\n]+)`|(\S+))[ \t]+[-\u2013\u2014]+[ \t]+(\S.{19,})$/gm)) ok.set(m[1] ?? m[2], m[3].trim());
  found.sort((a, b) => a.file.localeCompare(b.file) || a.line - b.line);
  return {
    files: added.size,
    findings: found.filter((f) => !ok.has(f.file)).map(({ file, line, rule, text }) => ({ file, line, rule, text })),
    accepted: found.filter((f) => ok.has(f.file)).map(({ file, line, rule }) => ({ file, line, rule, reason: ok.get(file) })),
  };
}

export function main(argv) {
  const opt = { repo: process.cwd() };
  let json = false;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--json') json = true;
    else if (['--repo', '--base', '--head', '--body-file'].includes(a) && argv[i + 1]) {
      const v = argv[++i];
      if (a === '--body-file') opt.body = fs.readFileSync(v, 'utf8'); else opt[a.slice(2)] = v;
    } else {
      process.stderr.write('Usage: slop-check [--repo DIR] [--base REF] [--head REF] [--body-file FILE] [--json]\nExit: 0 clean, 1 findings, 2 usage, 3 not measured\n');
      return 2;
    }
  }
  const r = check(opt);
  if (json) process.stdout.write(`${JSON.stringify(r)}\n`);
  else {
    for (const f of r.findings) process.stdout.write(`${f.file}:${f.line}  ${f.rule}  ${f.text}\n`);
    for (const f of r.accepted) process.stdout.write(`accepted  ${f.file}:${f.line}  ${f.rule}  ${f.reason}\n`);
    process.stdout.write(`slop-check: ${r.findings.length} findings in ${r.files} changed code files\n`);
  }
  return r.findings.length ? 1 : 0;
}
