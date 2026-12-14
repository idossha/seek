/**
 * Self-test of scripts/extract.mjs, the guard that keeps the site's key table, menu lists and
 * config table equal to the source (docs/ARCHITECTURE.md §7.3, §8.4, §8.18).
 *
 * What: the repository passes its own check; a key binding written in a form the parser does not
 * know, a new config key and a renamed menu title are each caught (driven red on modified copies
 * of the real source). Where the expectations come from: the Swift sources, read here directly.
 * Reproduce: cd website && node --test tests/unit/extract.test.ts. 2026-12-14.
 */
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { parseKeys, parseMenus, parseConfig, build } from '../../scripts/extract.mjs'

const src = (rel: string) => readFileSync(new URL(`../../../${rel}`, import.meta.url), 'utf8')
const keys = src('app/Sources/SeekShell/Keys.swift')
const actions = src('app/Sources/SeekShell/Actions.swift')
const config = src('core/Sources/SeekCore/Config.swift')
const bench = src('docs/BENCHMARKS.md')
const contract = src('docs/ARCHITECTURE.md')

test('the repository passes its own check, and the check finds things to compare', () => {
  const out = execFileSync('node', [new URL('../../scripts/extract.mjs', import.meta.url).pathname, '--check'], { encoding: 'utf8' })
  assert.match(out, /up to date/)
  const data = build()
  assert.ok(data.keys.length >= 10 && data.config.length >= 5 && data.menus.file.length >= 5)
  // spot facts an independent reader of §8.4 and §7.3 expects
  assert.ok(data.keys.some((k) => k.keys === '⌘K' && k.action === 'toggleMenu'))
  assert.ok(data.keys.some((k) => k.keys === '⇧Tab' && k.action === 'scopeOut'))
  assert.deepEqual(data.config.find((c) => c.key === 'maxResults')?.range, [1, 1000])
  assert.equal(data.config.find((c) => c.key === 'hotkey')?.default, '"option+space"')
})

test('a key binding in a form the parser does not know is caught', () => {
  const planted = keys.replace('if mods == .command && char == "y"', 'if mods.contains(.command), char == "y"')
  assert.notEqual(planted, keys)
  assert.throws(() => parseKeys(planted), /return statements/)
})

test('a new config key with no description is caught', () => {
  const planted = config.replace('if let v = dict["font"]', 'if let v = dict["opacity"] { _ = v }\n        if let v = dict["font"]')
  assert.ok(parseConfig(planted).keys.includes('opacity'))
  assert.throws(() => build({ keys, actions, config: planted, bench, contract }), /no description for \[opacity\]/)
  // and a key action with no description
  const action = keys.replace('return .togglePreview', 'return .toggleOpacity')
  assert.throws(() => build({ keys: action, actions, config, bench, contract }), /no description for \[toggleOpacity\]/)
})

test('a menu title is read from the source, not remembered', () => {
  const planted = actions.replace('ActionItem("Copy Name", .copyName),\n                ActionItem("Search in Folder"', 'ActionItem("Copy File Name", .copyName),\n                ActionItem("Search in Folder"')
  assert.notEqual(planted, actions)
  assert.ok(parseMenus(planted).file.includes('Copy File Name'))
  assert.equal(parseMenus(actions).file.at(-1), 'Search in Folder')
})

test('speed figures come from BENCHMARKS.md; a reworded or re-measured figure is caught', () => {
  const s = build().speed
  assert.equal(s.latency.rows.length, 7)
  assert.equal(s.latency.rows.find((r: { bucket: string }) => r.bucket === 'all').p50, 3.28)
  assert.match(s.bars[1].bar, /p50 ≤ 8 ms, p95 ≤ 25 ms/)
  assert.throws(() => build({ keys, actions, config, bench: bench.replace('wall time: 3.07 s', 'wall time: 3.1 s (re-run)'), contract }), /full walk/)
  assert.throws(() => build({ keys, actions, config, bench: bench.replace('= 0.183 % (bar 0.5 %)', '= 0.18 %'), contract }), /idle CPU/)
})
