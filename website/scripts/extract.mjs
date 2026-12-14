#!/usr/bin/env node
/**
 * Facts the site shows, read from the product's source (website/data/product.json).
 *
 * Source of truth: app/Sources/SeekShell/Keys.swift (`KeyMap.action`, the panel's key table, §8.4),
 * app/Sources/SeekShell/Actions.swift (`ActionList`, the ⌘K menu per kind, §8.18) and
 * core/Sources/SeekCore/Config.swift (`Config.parse`, the config keys and defaults, §7.3).
 * Output: website/data/product.json, committed, imported by the landing page's key map and by the
 * manual's tables. Never edit it by hand; change the source or the descriptions below and re-run.
 *
 *   node scripts/extract.mjs           write data/product.json
 *   node scripts/extract.mjs --check   exit 1 when data/product.json differs from the source
 *
 * Exit 0 clean, 1 stale or a source this script cannot account for, 2 a source file missing.
 * Each transformation, and the failure it prevents:
 *  1. Key bindings are parsed from `KeyMap.action`, and the number of `return .<action>` statements
 *     must equal the bindings parsed — a new key the parser does not understand fails here instead
 *     of silently missing from the site.
 *  2. Every parsed action needs a description below, and every description an action — a renamed
 *     action fails here instead of shipping a stale sentence.
 *  3. Menu titles are read from each `case .<kind>:` block of `ActionList.base`, with
 *     `openWithTitle` and `trashTitle` resolved — so the manual lists what the menu shows.
 *  4. Config keys are the `dict["…"]` reads of `Config.parse`, defaults from `defaultHotkey` /
 *     `defaultMaxResults` and the `maxResults` range from its `(lo...hi)` check; every key needs a
 *     description and every description a key.
 *  5. Speed figures are read from docs/BENCHMARKS.md and the bars from docs/ARCHITECTURE.md §10,
 *     each by a pattern that must match exactly once — a figure re-measured, reworded or removed
 *     there fails here, so the landing page never quotes a number the benchmarks file no longer has.
 * Needs no Mac and no toolchain: it reads text, so CI runs `--check` on any runner.
 */
import { readFileSync, writeFileSync, existsSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const SITE = join(dirname(fileURLToPath(import.meta.url)), '..')
const ROOT = join(SITE, '..')
const OUT = join(SITE, 'data', 'product.json')

const KEY_NAMES = { kVK_DownArrow: '↓', kVK_UpArrow: '↑', kVK_Return: '↩', kVK_Escape: 'Esc', kVK_Tab: 'Tab', kVK_Delete: '⌫' }
const MODS = { isEmpty: '', command: '⌘', control: '⌃', shift: '⇧', option: '⌥' }

/** What each action does, in the manual's words (docs/ARCHITECTURE.md §8.4, §8.14–8.18, §8.22). */
const ACTIONS = {
  moveDown: { does: 'Next row. In search history: a newer search, then back to what you typed.', group: 'Move' },
  moveUp: { does: 'Previous row. On the first row: recall your previous searches.', group: 'Move' },
  selectDown: { does: 'Next row (never enters search history).', group: 'Move' },
  selectUp: { does: 'Previous row (never enters search history).', group: 'Move' },
  open: { does: 'Open the selected item.', group: 'Act' },
  reveal: { does: 'Reveal it in Finder.', group: 'Act' },
  copyPath: { does: 'Copy its path. The panel stays open.', group: 'Act' },
  toggleMenu: { does: 'Open or close the action menu for the selected row.', group: 'Act' },
  trash: { does: 'Move the selected file or folder to the Trash. Asks first.', group: 'Act' },
  scopeIn: { does: 'Search inside the selected folder (on a file: inside its folder).', group: 'Folder' },
  scopeOut: { does: 'Leave the folder, one level.', group: 'Folder' },
  deleteBackward: { does: 'In an empty box: leave the folder, one level. Otherwise it deletes a character.', group: 'Folder' },
  togglePreview: { does: 'Show or hide the preview pane. Seek remembers the choice.', group: 'Panel' },
  hide: { does: 'Hide the panel. Clears the text, the folder and the recall.', group: 'Panel' },
}

/** The config keys, in the manual's words (§7.3, §8.18, §8.21). */
const CONFIG = {
  hotkey: { meaning: 'The shortcut that opens the panel: `command`, `option`, `control`, `shift` plus a key, joined with `+`.', example: '"control+option+k"' },
  roots: { meaning: 'The folders to index, replacing the default ones. `~` is allowed. The built-in exclusions still apply.', example: '["~", "/Volumes/Archive"]' },
  exclude: { meaning: 'Added to the built-in exclusions: a path skips that folder’s contents, a bare name any folder of that name, a path ending any folder ending in it.', example: '["~/scratch", "build", "vendor/cache"]' },
  maxResults: { meaning: 'How many results the panel asks for.', example: '100' },
  font: { meaning: 'A font family for every text in the panel, monospaced ones included.', example: '"Menlo"' },
  terminal: { meaning: 'What Open in Terminal runs: a list of words with `{dir}`, run directly, never through a shell.', example: '["/usr/bin/open", "-a", "Terminal", "{dir}"]' },
  editor: { meaning: 'What Open in Editor runs: a list of words with `{file}` or `{dir}`, run directly, never through a shell.', example: '["/usr/bin/open", "{file}"]' },
}

class Unaccounted extends Error {}

function read(rel) {
  const p = join(ROOT, rel)
  if (!existsSync(p)) {
    console.error(`extract: ${rel} not found`)
    process.exit(2)
  }
  return readFileSync(p, 'utf8')
}

/** The body of the first function whose signature contains `marker`, by brace counting. */
function body(src, marker) {
  const at = src.indexOf(marker)
  if (at < 0) throw new Unaccounted(`no ${marker}`)
  // the body starts at the first `{` after the parameter list's `)`
  const i = src.indexOf('{', src.indexOf(')', at))
  let depth = 0
  for (let j = i; j < src.length; j += 1) {
    if (src[j] === '{') depth += 1
    if (src[j] === '}' && --depth === 0) return src.slice(i + 1, j)
  }
  throw new Unaccounted(`unbalanced ${marker}`)
}

export function parseKeys(src) {
  const fn = body(src, 'public static func action(keyCode')
  const bindings = []
  let statements = 0
  const add = (mods, key, action) => bindings.push({ keys: `${MODS[mods]}${key}`, action })
  let caseKeys = null
  let modsBlock = null
  for (const raw of fn.split('\n')) {
    const line = raw.trim()
    let m
    if ((m = /^case (kVK_\w+) where mods(?:\.(isEmpty)| == \.(\w+)): return \.(\w+)$/.exec(line))) {
      add(m[2] ?? m[3], KEY_NAMES[m[1]] ?? m[1], m[4])
      statements += 1
      caseKeys = null
    } else if ((m = /^case (kVK_\w+)(?:, kVK_\w+)*:$/.exec(line))) {
      caseKeys = KEY_NAMES[m[1]] ?? m[1]
    } else if (caseKeys && (m = /^if mods(?:\.(isEmpty)| == \.(\w+)) \{ return \.(\w+) \}$/.exec(line))) {
      add(m[1] ?? m[2], caseKeys, m[3])
      statements += 1
    } else if ((m = /^if mods == \.(\w+) \{$/.exec(line))) {
      modsBlock = m[1]
      caseKeys = null
    } else if (modsBlock && (m = /^case ((?:"\w", )*"\w"): return \.(\w+)$/.exec(line))) {
      for (const c of m[1].match(/\w/g)) add(modsBlock, c.toUpperCase(), m[2])
      statements += 1
    } else if ((m = /^if mods == \.(\w+) && char == "(\w)" \{ return \.(\w+) \}$/.exec(line))) {
      add(m[1], m[2].toUpperCase(), m[3])
      statements += 1
    } else if (/^default:/.test(line)) {
      caseKeys = null
    }
  }
  // `case "n", "j"` is one return statement for two bindings, so statements are counted, not bindings
  const returns = (fn.match(/return \.\w+/g) ?? []).length
  if (statements !== returns || returns === 0) {
    throw new Unaccounted(`KeyMap.action has ${returns} return statements; the parser understood ${statements}. Teach scripts/extract.mjs the new form.`)
  }
  return bindings
}

export function parseMenus(src) {
  const titles = {
    openWithTitle: /openWithTitle = "([^"]+)"/.exec(src)?.[1],
    trashTitle: /trashTitle = "([^"]+)"/.exec(src)?.[1],
  }
  const fn = body(src, 'private static func base(for hit')
  const menus = {}
  for (const kind of ['file', 'directory', 'app']) {
    const block = new RegExp(`case \\.${kind}:([\\s\\S]*?)(?=case \\.|$)`).exec(fn)?.[1]
    if (!block) throw new Unaccounted(`no case .${kind} in ActionList.base`)
    menus[kind] = [...block.matchAll(/ActionItem\((?:"([^"]+)"|(\w+))/g)].map((m) => m[1] ?? titles[m[2]])
    if (menus[kind].some((t) => !t)) throw new Unaccounted(`unresolved title in case .${kind}`)
  }
  return { ...menus, trash: titles.trashTitle }
}

export function parseConfig(src) {
  const keys = [...src.matchAll(/dict\["(\w+)"\]/g)].map((m) => m[1])
  const loop = /for key in \[((?:"\w+", )*"\w+")\]/.exec(src)
  if (loop) keys.push(...loop[1].match(/\w+/g))
  const range = /\((\d+)\.\.\.(\d+)\)\.contains\(n\.intValue\)/.exec(src)
  const defaults = {
    hotkey: /defaultHotkey = "([^"]+)"/.exec(src)?.[1],
    maxResults: /defaultMaxResults = (\d+)/.exec(src)?.[1],
  }
  if (!range || !defaults.hotkey || !defaults.maxResults) throw new Unaccounted('Config.swift: default or range not found')
  return {
    keys: [...new Set(keys)],
    defaults: {
      hotkey: `"${defaults.hotkey}"`,
      roots: 'your home folder, iCloud Drive and ~/Library/CloudStorage',
      exclude: '[]',
      maxResults: defaults.maxResults,
      font: 'the system font',
      terminal: 'Ghostty when installed, else Terminal',
      editor: 'Ghostty with nvim when installed, else the file’s default app',
    },
    range: [Number(range[1]), Number(range[2])],
  }
}

/** The one match of `re` in `text`; anything else means the source changed under the site. */
function one(text, re, what) {
  const all = [...text.matchAll(new RegExp(re.source, re.flags.includes('g') ? re.flags : `${re.flags}g`))]
  if (all.length !== 1) throw new Unaccounted(`benchmarks: ${what} matched ${all.length} times (want 1)`)
  return all[0]
}

export function parseSpeed(bench, contract) {
  const bars = {}
  for (const n of [1, 2, 3, 4, 5, 6, 7]) {
    const m = one(contract, new RegExp(`^\\| ${n} \\| ([^|]+?) \\| ([^|]+?) \\|$`, 'm'), `§10 row ${n}`)
    bars[n] = { metric: m[1], bar: m[2] }
  }
  const idle = one(bench, /2026-12-13, commit `ad8f230`, `\[M2Max\]`:\n\n```\n([\s\S]*?)```/, 'the idle §10 #1 run')[1]
  const rows = [...idle.matchAll(/^(1|2|3|4|5-8|9-20|all)\s+(\d+)\s+(\d+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+ok$/gm)].map((m) => ({
    bucket: m[1],
    queries: Number(m[2]),
    p50: Number(m[4]),
    p95: Number(m[5]),
    max: Number(m[6]),
  }))
  if (rows.length !== 7) throw new Unaccounted(`benchmarks: the idle run has ${rows.length} rows (want 7)`)
  const corpus = one(idle, /^corpus: (\d+) entries/m, 'the idle corpus size')[1]
  const loaded = one(bench, /bucket-3 p50 \(([\d.]+)–([\d.]+) ms\) sits just over/, 'the loaded bucket-3 p50')
  const launch = one(bench, /\| synthetic 1\.2 M \(`--save-snapshot`; 2,000 frecent files in that `SEEK_HOME`\) \| 1,200,000 \| the G1 query ×4 \| ([\d. /]+) ms \|/, 'launch to answer through the Engine')[1]
  const walk = one(bench, /^entries: (\d+) \((\d+) files, (\d+) directories\)\nunreadable directories: 0\nwall time: ([\d.]+) s$/m, 'the full walk')
  const changes = [...bench.matchAll(/^change-to-searchable: (.+) visible after (\d+) ms$/gm)].map((m) => Number(m[2]))
  if (changes.length !== 6) throw new Unaccounted(`benchmarks: ${changes.length} change-to-searchable lines (want 6)`)
  const reps = one(bench, /one warm-up then (\d+) timed runs each/, 'the runs per query')[1]
  const big = one(bench, /\((\d+\.\d+)–(\d+\.\d+) MB footprint\) still holds/, 'the 1.2 M footprint through the Engine')
  const memory = one(bench, /met — (\d+) MB after a walk, (\d+) MB loaded, at 611 k entries/, 'the footprint after a walk')
  const cpu = one(bench, /idle, panel hidden: ([\d.]+) s CPU over ([\d.]+) s wall = ([\d.]+) % \(bar 0\.5 %\)/, 'idle CPU')
  const summon = one(bench, /summon, handler to before orderFront \(quiet\), n=50: p50 ([\d.]+) ms, p95 ([\d.]+) ms/, 'the quiet summon path')
  const machine = one(bench, /^Provenance: `\[M2Max\]` = (Apple M2 Max \(8P\+4E\), 32 GB, macOS [\d.]+)/m, 'the machine')[1]
  return {
    machine,
    bars,
    latency: { date: '2026-12-13', commit: 'ad8f230', entries: Number(corpus), repsPerQuery: Number(reps), rows },
    loadedBucket3: [Number(loaded[1]), Number(loaded[2])],
    launchMs: launch.split('/').map((x) => Number(x.trim())),
    walk: { entries: Number(walk[1]), seconds: Number(walk[4]) },
    changeMs: [Math.min(...changes), Math.max(...changes)],
    footprintMB: { afterWalk: Number(memory[1]), loaded: Number(memory[2]), at1200k: [Number(big[1]), Number(big[2])] },
    idleCpuPercent: Number(cpu[3]),
    quietSummonMs: { p50: Number(summon[1]), p95: Number(summon[2]) },
  }
}

/** Both maps must name exactly the source's set: a missing or an extra description fails. */
function same(kind, source, described) {
  const a = [...new Set(source)].sort()
  const b = Object.keys(described).sort()
  const missing = a.filter((x) => !b.includes(x))
  const extra = b.filter((x) => !a.includes(x))
  if (missing.length || extra.length) {
    throw new Unaccounted(`${kind}: no description for [${missing}], description for nothing [${extra}] (scripts/extract.mjs)`)
  }
}

export function build(
  sources = {
    keys: read('app/Sources/SeekShell/Keys.swift'),
    actions: read('app/Sources/SeekShell/Actions.swift'),
    config: read('core/Sources/SeekCore/Config.swift'),
    bench: read('docs/BENCHMARKS.md'),
    contract: read('docs/ARCHITECTURE.md'),
  },
) {
  const keys = parseKeys(sources.keys)
  same('key actions', keys.map((k) => k.action), ACTIONS)
  const menus = parseMenus(sources.actions)
  const cfg = parseConfig(sources.config)
  same('config keys', cfg.keys, CONFIG)
  const speed = parseSpeed(sources.bench, sources.contract)
  return {
    '//': 'Written by website/scripts/extract.mjs from Keys.swift, Actions.swift, Config.swift, docs/BENCHMARKS.md and docs/ARCHITECTURE.md §10. Never edit by hand.',
    keys: keys.map((k) => ({ ...k, ...ACTIONS[k.action] })),
    menus,
    config: cfg.keys.map((key) => ({
      key,
      default: cfg.defaults[key],
      ...CONFIG[key],
      ...(key === 'maxResults' ? { range: cfg.range } : {}),
    })),
    speed,
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  let text
  try {
    text = JSON.stringify(build(), null, 2) + '\n'
  } catch (e) {
    if (!(e instanceof Unaccounted)) throw e
    console.error(`extract: ${e.message}`)
    process.exit(1)
  }
  if (process.argv.includes('--check')) {
    const current = existsSync(OUT) ? readFileSync(OUT, 'utf8') : ''
    if (current !== text) {
      console.error('extract: website/data/product.json is stale; run node website/scripts/extract.mjs')
      process.exit(1)
    }
    const data = JSON.parse(text)
    console.log(`extract: up to date (${data.keys.length} key bindings, ${data.config.length} config keys, menus for ${Object.keys(data.menus).length - 1} kinds)`)
  } else {
    writeFileSync(OUT, text)
    console.log('extract: wrote website/data/product.json')
  }
}
