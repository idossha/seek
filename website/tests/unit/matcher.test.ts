/**
 * The demo matcher's rules that the landing page's exhibits show (docs/ARCHITECTURE.md §3, §5).
 *
 * What: folding (§3), token order (§5.1), the typo tier and its order (§5.3), the short-token rule
 * (§5.10), and learning from an opened item (§5.6) — each on rows of the shipped sample, the way the
 * exhibits use them. Where the expectations come from: the contract's sentences and the §12 cases
 * (G1–G5, K-2-cold, K-2), not this matcher's output; the engine's own answers on the same sample are
 * tests/unit/agreement.test.ts. Reproduce: cd website && node --test tests/unit/matcher.test.ts.
 * 2026-12-14.
 */
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { Index, fold, record, type Frecency, type Item } from '../../.vitepress/theme/matcher.ts'

const sample: { items: Item[] } = JSON.parse(readFileSync(new URL('../../public/data/sample.json', import.meta.url), 'utf8'))
const index = new Index(sample.items)
const name = (p: string) => p.slice(p.lastIndexOf('/') + 1)
const top = (q: string, opts = {}) => index.search(q, opts).hits

test('§3: precomposed, decomposed, unaccented and capitalised spellings fold alike', () => {
  for (const s of ['Dörrfeld', 'Dörrfeld', 'Dorrfeld', 'DÖRRFELD']) assert.equal(fold(s).text, 'dorrfeld')
  // a decomposed name keeps UTF-16 offsets of the unfolded text: the mark is skipped, not counted
  assert.deepEqual(fold('Dör').map, [0, 1, 3])
})

test('§5.1: token order carries no meaning (G1, G2)', () => {
  assert.deepEqual(top('tavrin 2018').map((h) => h.item.path), top('2018 tavrin').map((h) => h.item.path))
  assert.match(name(top('tavrin 2018')[0].item.path), /^Tavrin_2018_Precise/)
})

test('§5.3: a transposed name is found by the typo tier, below every strict hit (G3)', () => {
  const hits = top('tarvin')
  assert.ok(hits.length > 0)
  assert.ok(hits.every((h) => h.tier === 'typo'))
  assert.ok(hits.slice(0, 3).some((h) => name(h.item.path).startsWith('Tavrin_2018')))
  // a correct spelling never opens the typo tier (X4)
  assert.ok(top('tavrin').every((h) => h.tier === 'strict'))
})

test('§3, §5: an accent typed without the accent, and with it, find both stored forms (G5)', () => {
  for (const q of ['dorrfeld', 'dörrfeld']) {
    const titles = top(q).map((h) => fold(h.title).text)
    assert.ok(titles.filter((t) => t.startsWith('dorrfeld_')).length >= 2, q)
  }
})

test('§5.10: a missed one- or two-letter token never hides the paper (K-1)', () => {
  const hit = top('brask et al 2025').find((h) => name(h.item.path).startsWith('Brask_2025'))
  assert.ok(hit, 'the paper is a hit')
  assert.equal(hit.tier, 'partial')
})

test('§5.6: cold, the folder wins (K-2-cold); opened once under the query, the paper is first (K-2)', () => {
  const now = 1_800_000_000
  const cold = top('brask 2025', { now })
  assert.equal(cold[0].item.kind, 'directory')
  const paper = cold.find((h) => name(h.item.path).startsWith('Brask_2025'))
  assert.ok(paper)
  const fre: Frecency = new Map()
  record(fre, paper.item.path, 'brask 2025', now)
  assert.equal(top('brask 2025', { now, frecency: fre })[0].item.path, paper.item.path)
  // the learned item is first for a prefix of the query too, and the empty box lists it as recent
  assert.equal(top('brask', { now, frecency: fre })[0].item.path, paper.item.path)
  assert.deepEqual(top('', { now, frecency: fre }).map((h) => h.item.path), [paper.item.path])
})

test('§5.9: a scope keeps entries strictly below it; empty text lists its children, folders first', () => {
  const reefs = '/Users/user/Research/reference_library/Marine-Ecology/Coral-Reefs'
  const listed = top('', { scope: reefs })
  assert.ok(listed.length > 3)
  assert.ok(listed.every((h) => h.item.path.startsWith(`${reefs}/`) && !h.item.path.slice(reefs.length + 1).includes('/')))
  const firstFile = listed.findIndex((h) => h.item.kind !== 'directory')
  assert.ok(listed.slice(firstFile).every((h) => h.item.kind !== 'directory'))
  assert.ok(top('tavrin', { scope: reefs }).every((h) => h.item.path.startsWith(`${reefs}/`)))
})
