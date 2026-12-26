#!/usr/bin/env bash
# E2E test: run slop-check on real git branches in a temporary repo.
# Each case is one way the checker can go wrong. The list came before the code.
#
#   Misses:       1 copied block  2 export with no user  3 export only a test uses
#                 4 one-off file  5 test with no assertion  6 assertion always true
#                 7 empty catch
#   False alarms: 8 moved file  9 old slop in an untouched file  10 used export
#                 11 published package  12 framework name  13 config wires the file
#                 14 helper asserts  15 catch with a reason  16 copied settings
#                 17 file name with a space  18 test file found by a runner
#                 19 reset helper for tests  20 docs-only change
#   Gate:         21 Slop-ok clears that path only  22 short reason clears nothing
#                 23 unreadable base exits 3, never 0  24 dirty tree is not judged
#   Review found: 25 run from a subfolder  26 user git settings  27 function() test
#                 28 framework exports  29 tool config  30 Go file  31 reason on the next line
#                 32 example in a code block  33 path with a space  34 catch on two lines
#                 35 catch text in a comment  36 regex in a test  37 file with a tab in its name
#                 38 empty file and mode change  39 catch after a URL  40 catch in a block comment
#                 41 branch that is not checked out, 42-46 template literal
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/slop-check.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0; repo="$tmp/repo"
g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null "$@"; }
put() { mkdir -p "$(dirname "$repo/$1")"; cat > "$repo/$1"; }
block() { for i in $(seq 1 18); do echo "  total += rates[$i] * weights.item$i - offset($i);"; done; }

git init -q -b main "$repo"
echo '{"name":"app","private":true,"scripts":{"seed":"node scripts/seed.mjs"}}' | put package.json
echo '{"name":"lib"}' | put packages/lib/package.json
{ echo 'export function price(rates, weights, offset) {'; echo '  let total = 0;'; block; echo '  return total;'; echo '}'; } | put src/price.ts
{ echo 'import { price } from "./price";'; echo 'price();'; echo 'try { price(); } catch (e) {}'; } | put src/main.ts
g add -A; g commit -qm base; g branch base

# case NAME EXIT PATTERN [args...]: the branch holds the files put since `start`
start() { g checkout -q -f base; g clean -fdq; g checkout -q -B work; }
case_() {
  local name=$1 want=$2 pattern=$3; shift 3
  g add -A; g commit -qm change --allow-empty
  local out rc; out=$("$here/slop-check" --repo "$repo" --base base "$@" 2>&1); rc=$?
  if [ "$rc" -eq "$want" ] && grep -qE -- "$pattern" <<<"$out"; then pass=$((pass+1)); echo "ok   $name"
  else fail=$((fail+1)); echo "FAIL $name (exit $rc, wanted $want /$pattern/)"; sed 's/^/     /' <<<"$out"; fi
}

start; { echo 'export function cost(rates, weights, offset) {'; echo '  let total = 0;'; block; echo '  return total;'; echo '}'; echo 'cost();'; } | put src/cost.ts
case_ "1 copied block" 1 'src/cost.ts:[0-9]+  copied-block  .*src/price.ts'
start; echo 'export function orphan() { return 1; }' | put src/orphan.ts; case_ "2 export with no user" 1 'src/orphan.ts:1  unused-export  Nothing uses orphan'
start; echo 'export function solo() { return 1; }' | put src/solo.ts; printf 'import { solo } from "./solo";\ntest("solo", () => { expect(solo()).toBe(1); });\n' | put src/solo.test.ts
case_ "3 export only a test uses" 1 'src/solo.ts:1  unused-export  Only tests use solo'
start; echo 'console.log(1);' | put scripts/fix-once.mjs; case_ "4 one-off file" 1 'scripts/fix-once.mjs:1  one-off-file'
start; printf 'test("runs", async () => {\n  await page.goto("/");\n});\n' | put src/a.test.ts; case_ "5 test with no assertion" 1 'src/a.test.ts:1  test-cannot-fail'
start; printf 'test("yes", () => {\n  expect(true).toBe(true);\n});\n' | put src/a.test.ts; case_ "6 assertion always true" 1 'src/a.test.ts:2  test-cannot-fail'
start; printf 'function f() { try { g(); } catch {} }\nf();\n' | put src/f.ts; case_ "7 empty catch" 1 'src/f.ts:1  empty-catch'
start; g mv src/price.ts src/pricing.ts; sed 's#./price#./pricing#' "$repo/src/main.ts" > "$tmp/m"; put src/main.ts < "$tmp/m"
case_ "8 moved file" 0 '0 findings'
start; echo 'export const n = 1; console.log(n);' | put src/n.ts; case_ "9 old slop in an untouched file" 0 '0 findings'
start; echo 'export function used() { return 1; }' | put src/used.ts; printf 'import { used } from "./used";\nused();\n' | put src/uses.ts; case_ "10 used export" 0 '0 findings'
start; echo 'export function api() { return 1; }' | put packages/lib/index.ts; case_ "11 published package" 0 '0 findings'
start; echo 'export async function GET() { return new Response("ok"); }' | put src/route.ts; case_ "12 framework name" 0 '0 findings'
start; echo 'console.log(1);' | put scripts/seed.mjs; case_ "13 config wires the file" 0 '0 findings'
start; printf 'function same(a) { expect(a).toBe(1); }\ntest("helper", () => {\n  same(1);\n});\n' | put src/a.test.ts; case_ "14 helper asserts" 0 '0 findings'
start; printf 'function f() { try { g(); } catch { /* the cache is optional */ } }\nf();\n' | put src/f.ts; case_ "15 catch with a reason" 0 '0 findings'
start; { echo 'export default {'; block; echo '};'; } | put sites/a.config.ts; { echo 'export default {'; block; echo '};'; } | put sites/b.config.ts; case_ "16 copied settings" 0 '0 findings'
start; echo 'export function orphan() { return 1; }' | put 'src/two words.ts'; case_ "17 file name with a space" 1 'src/two words.ts:1  unused-export'
start; printf 'test("t", () => {\n  expect(f()).toBe(1);\n});\n' | put scripts/deploy.test.ts; case_ "18 test file found by a runner" 0 '0 findings'
start; echo 'export function resetCache() {}' | put src/cache.ts; printf 'import { resetCache } from "./cache";\nresetCache();\n' | put src/cache.test.ts; case_ "19 reset helper for tests" 0 '0 findings'
start; echo '# Notes' | put docs/notes.md; case_ "20 docs-only change" 0 '0 findings in 0 changed'
two() { start; echo 'export function orphan() { return 1; }' | put src/orphan.ts; echo 'export function lone() { return 1; }' | put src/lone.ts; }
two; echo '- Slop-ok: `src/orphan.ts` - the next change in this stack calls it' > "$tmp/body"; case_ "21 Slop-ok clears that path only" 1 '^slop-check: 1 findings' --body-file "$tmp/body"
two; echo 'Slop-ok: src/orphan.ts - fine' > "$tmp/body"; case_ "22 short reason clears nothing" 1 '^slop-check: 2 findings' --body-file "$tmp/body"
start; case_ "23 unreadable base exits 3" 3 'not measured' --base no-such-ref
bad() { start; echo 'export function orphan() { return 1; }' | put src/orphan.ts; }
bad; root=$repo; g add -A; g commit -qm c; repo="$root/src"; case_ "25 run from a subfolder" 1 'src/orphan.ts:1  unused-export'; repo=$root
bad; g config diff.noprefix true; g config diff.relative true; case_ "26 user git settings" 1 'src/orphan.ts:1  unused-export'; g config --unset diff.noprefix; g config --unset diff.relative
start; printf 'it("adds", function () {\n  expect(f(1)).toBe(2);\n});\n' | put src/a.test.ts; case_ "27 function() test" 0 '0 findings'
start; echo 'export const Primary = {};' | put src/a.stories.tsx; echo 'export async function onRequestGet() {}' | put functions/a.ts; case_ "28 framework exports" 0 '0 findings'
start; echo 'export default {};' | put drizzle.config.ts; case_ "29 tool config" 0 '0 findings'
start; echo 'package health' | put internal/health/probe.go; case_ "30 Go file" 0 '0 findings'
bad; printf 'Slop-ok: src/orphan.ts -\n\n## What this change does in detail\n' > "$tmp/body"; case_ "31 reason on the next line" 1 '^slop-check: 1 findings' --body-file "$tmp/body"
bad; printf '```text\nSlop-ok: src/orphan.ts - this is only an example line\n```\n' > "$tmp/body"; case_ "32 example in a code block" 1 '^slop-check: 1 findings' --body-file "$tmp/body"
start; echo 'export function orphan() { return 1; }' | put 'src/two words.ts'; echo 'Slop-ok: `src/two words.ts` - the next change in this stack calls it' > "$tmp/body"; case_ "33 path with a space" 0 '^accepted' --body-file "$tmp/body"
start; printf 'function f() { try { g(); } catch (e) {\n} }\nf(); h().catch(() => {});\n' | put src/f.ts; case_ "34 catch on two lines" 1 '^slop-check: 2 findings'
start; printf '// an empty catch {} hides errors\nconst s = "catch {}"; console.log(s);\n' | put src/f.ts; case_ "35 catch text in a comment" 0 '0 findings'
start; printf 'test("r", () => {\n  const a = b.replace(/\\)/g, "");\n  expect(a).toBe("");\n});\n' | put src/a.test.ts; case_ "36 regex in a test" 0 '0 findings'
start; echo 'export function orphan() { return 1; }' | put "src/a$(printf '\t')b.ts"; case_ "37 file with a tab in its name" 3 'not measured'
start; : > "$repo/src/__init__.py"; chmod +x "$repo/src/main.ts"; case_ "38 empty file and mode change" 0 '0 findings'
start; printf 'fetch("https://x.example/a").catch(() => {});\n' | put src/u.ts; case_ "39 catch after a URL" 1 'src/u.ts:1  empty-catch'
start; printf '/* old:\ntry { g(); } catch {}\n*/\nconsole.log(1);\n' | put src/f.ts; case_ "40 catch in a block comment" 0 '0 findings'
bad; g add -A; g commit -qm c; g branch -f other; start; case_ "41 branch that is not checked out" 1 'src/orphan.ts:1  unused-export' --head other
start; printf 'console.log(`<script>try { a() } catch (e) {}</script>`);\n' | put src/f.ts; case_ "42 catch text in a template" 0 '0 findings'
start; printf 'const id = 1;\nfetch(`https://x.example/${id}`).catch(() => {});\n' | put src/f.ts; case_ "43 catch after a URL template" 1 'src/f.ts:2  empty-catch'
start; { echo 'const re = /[`]/; console.log(re,'; for i in $(seq 40); do printf '${a}'; done; echo ');'; } | put src/f.js; case_ "44 unpaired backtick does not hang" 0 '0 findings'
start; printf 'const id = 1;\nconsole.log(`id ${JSON.stringify({ id })}`);\nfetch("/a").catch(() => {});\nconsole.log(`<script>try{}catch(e){}</script>`);\n' | put src/f.ts; case_ "45 braces inside an interpolation" 1 'src/f.ts:3  empty-catch'
start; printf 'const id = 1;\nconsole.log(`id ${JSON.stringify({ id })}`);\nconsole.log(`<script>try{}catch(e){}</script>`);\n' | put src/f.ts; case_ "46 catch text after such a template" 0 '0 findings'
start; echo 'export function later() { return 1; }' | put src/later.ts; g stash -qu; g commit -qm empty --allow-empty; g stash pop -q
out=$("$here/slop-check" --repo "$repo" --base base); rc=$?
if [ $rc -eq 0 ]; then pass=$((pass+1)); echo "ok   24 dirty tree is not judged"; else fail=$((fail+1)); echo "FAIL 24 dirty tree is not judged: $out"; fi
echo "$pass passed, $fail failed"; [ "$fail" -eq 0 ]
