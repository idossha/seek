/**
 * The demo matcher against the real engine, on the same entries (docs/ARCHITECTURE.md §5, §9).
 *
 * What: for every query of tests/fixtures/engine-queries.json, the website's matcher
 * (.vitepress/theme/matcher.ts) over public/data/sample.json, compared with the engine's answer.
 * Gates: top-1 agreement ≥ 90 % over all queries (the owner's bar), and for every `gate` query the
 * engine's top-1 is in the demo's top 3; title emphasis agrees on the top-1 rows that agree.
 * Where the numbers come from: tests/fixtures/engine-top.json is written by
 * `website/scripts/export-sample.sh` through `seek-cli query <q> --sample 3000 --json` — the real
 * engine, an independent reader of the same sample — never by this matcher.
 * Reproduce: cd website && node --test tests/unit/agreement.test.ts (prints the agreement line).
 * Deliberately elsewhere: ranking rules themselves (core RelevanceTests); the panel (tests/browser).
 * 2026-12-14.
 */
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { Index, type Item } from '../../.vitepress/theme/matcher.ts'

const read = (p: string) => JSON.parse(readFileSync(new URL(p, import.meta.url), 'utf8'))
const sample: { items: Item[] } = read('../../public/data/sample.json')
const fixture: { sample: number; answers: { query: string; hits: { path: string; titleMatches: number[]; tier: string }[] }[] } =
  read('../fixtures/engine-top.json')
const { gate }: { gate: string[] } = read('../fixtures/engine-queries.json')
const index = new Index(sample.items)

test('the fixture has answers to compare', () => {
  assert.ok(fixture.answers.length >= 40, `${fixture.answers.length} answers`)
  assert.ok(sample.items.length > fixture.sample, 'the sample holds the named entries too')
  for (const q of gate) assert.ok(fixture.answers.some((a) => a.query === q), `gate query ${q} has an engine answer`)
})

test('top-1 agrees with the engine on at least 90 % of the queries; gate queries in the top 3', () => {
  let agree = 0
  let top3 = 0
  let top5 = 0
  const misses: string[] = []
  const gateMisses: string[] = []
  for (const a of fixture.answers) {
    const mine = index.search(a.query, { limit: 5 }).hits
    const want = a.hits[0]?.path
    const got = mine[0]?.item.path
    if (want === got) agree += 1
    else misses.push(`${a.query}: engine ${want ?? '(none)'} / demo ${got ?? '(none)'}`)
    if (a.hits.length === mine.length && a.hits.every((h, i) => mine[i].item.path === h.path)) top5 += 1
    const inTop3 = want === undefined ? mine.length === 0 : mine.slice(0, 3).some((h) => h.item.path === want)
    if (inTop3) top3 += 1
    if (gate.includes(a.query) && !inTop3) gateMisses.push(a.query)
  }
  const n = fixture.answers.length
  console.log(
    `engine agreement: top-1 ${agree}/${n} (${((100 * agree) / n).toFixed(1)} %), engine top-1 in demo top-3 ${top3}/${n}; ` +
      `gate queries in top 3: ${gate.length - gateMisses.length}/${gate.length}; whole top 5 identical ${top5}/${n}`,
  )
  for (const m of misses) console.log(`  top-1 differs: ${m}`)
  assert.deepEqual(gateMisses, [])
  assert.ok(agree / n >= 0.9, `top-1 agreement ${agree}/${n}`)
})

// Stricter than the owner's bar, because the port was exact when it was written (196/196 rows,
// 2026-12-14): with the app bonus removed, top-1 still agrees on 96 %, so only a row-by-row check
// catches a rule that drifted. When the engine's ranking changes on purpose, regenerate the fixture
// (scripts/export-sample.sh) and bring the port along; never loosen this to get green.
test('every row of every top 5 is the engine row: path, order, tier and emphasised offsets', () => {
  let rows = 0
  const differ: string[] = []
  for (const a of fixture.answers) {
    const mine = index.search(a.query, { limit: 5 }).hits
    if (mine.length !== a.hits.length) differ.push(`${a.query}: ${mine.length} rows, engine ${a.hits.length}`)
    a.hits.forEach((h, i) => {
      rows += 1
      const m = mine[i]
      const same = m && m.item.path === h.path && m.tier === h.tier && JSON.stringify(m.titleMatches) === JSON.stringify(h.titleMatches)
      if (!same) differ.push(`${a.query} row ${i + 1}: engine ${h.path} ${h.tier} [${h.titleMatches}] / demo ${m ? `${m.item.path} ${m.tier} [${m.titleMatches}]` : '(none)'}`)
    })
  }
  console.log(`rows identical: ${rows - differ.length}/${rows}`)
  assert.ok(rows >= 150, `${rows} rows compared`)
  assert.deepEqual(differ, [])
})
