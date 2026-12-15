/**
 * Display helpers shared by the demo panel and the exhibits — the row text rules of
 * docs/ARCHITECTURE.md §8.3 (title with matched characters emphasised, parent with `~`) and §8.20
 * (the relative date), applied to the sample index.
 */
import type { Item } from './matcher.ts'

/** The sample's invented home (`SyntheticTree.home`), shown as `~` like any home. */
export const HOME = '/Users/user'
/** The relevance runner's fixed clock, so learned items behave as in the engine. */
export const CLOCK = 1_800_000_000
/** Row dates are read against a clock three days later, so the newest sample items read `3d`. */
export const DISPLAY_NOW = CLOCK + 3 * 86_400

export const tilde = (p: string) => (p === HOME ? '~' : p.startsWith(`${HOME}/`) ? `~${p.slice(HOME.length)}` : p)
export const parentOf = (p: string) => tilde(p.slice(0, Math.max(1, p.lastIndexOf('/'))))
export const nameOf = (p: string) => p.slice(p.lastIndexOf('/') + 1)

export const kindLabel = (k: Item['kind']) => (k === 'app' ? 'Application' : k === 'directory' ? 'Folder' : 'File')

const monthYear = new Intl.DateTimeFormat('en-GB', { month: 'short', year: 'numeric', timeZone: 'UTC' })

/** §8.20 `RowDate`: `now`, `Nm`, `Nh`, `Nd` under 30 days, then month and year; nothing for apps. */
export function rowDate(item: Item, now = DISPLAY_NOW): string {
  if (item.kind === 'app') return ''
  const age = now - item.mtime
  if (age < 60) return 'now'
  if (age < 3600) return `${Math.floor(age / 60)}m`
  if (age < 86_400) return `${Math.floor(age / 3600)}h`
  if (age < 30 * 86_400) return `${Math.floor(age / 86_400)}d`
  return monthYear.format(new Date(item.mtime * 1000))
}

/** The title cut into runs, matched (`m`) or not, from UTF-16 offsets. */
export function segments(title: string, matches: number[]): { t: string; m: boolean }[] {
  const set = new Set(matches)
  const out: { t: string; m: boolean }[] = []
  for (let i = 0; i < title.length; i += 1) {
    const m = set.has(i)
    // keep a surrogate pair or a base letter with its combining mark in one run
    const last = out[out.length - 1]
    if (last && last.m === m) last.t += title[i]
    else out.push({ t: title[i], m })
  }
  return out
}

const TYPES: Record<string, string> = {
  pdf: 'PDF document', png: 'PNG image', heic: 'HEIC image', md: 'Markdown text', txt: 'Plain text',
  py: 'Python script', swift: 'Swift source', rs: 'Rust source', ts: 'TypeScript source', tsx: 'TypeScript source',
  js: 'JavaScript source', lua: 'Lua script', json: 'JSON', yaml: 'YAML', toml: 'TOML', c: 'C source', h: 'C header',
  cpp: 'C++ source', go: 'Go source', sh: 'Shell script', zsh: 'Shell script', html: 'HTML text', css: 'CSS',
  csv: 'CSV text', xlsx: 'Spreadsheet', docx: 'Word document', zip: 'ZIP archive', key: 'Presentation',
  ipynb: 'Notebook', m: 'MATLAB source', log: 'Log file', db: 'Database', conf: 'Configuration',
}

/** A short type description by extension, for the preview pane (the app asks the system). */
export function typeOf(item: Item): string {
  if (item.kind === 'app') return 'Application'
  if (item.kind === 'directory') return 'Folder'
  const name = nameOf(item.path)
  const dot = name.lastIndexOf('.')
  const ext = dot > 0 ? name.slice(dot + 1).toLowerCase() : ''
  return TYPES[ext] ?? (ext ? `${ext.toUpperCase()} file` : 'Document')
}

/** The middle of a long chip label gives way first (§8.15: truncated in the middle). */
export function middle(s: string, max = 26): string {
  if (s.length <= max) return s
  const half = Math.floor((max - 1) / 2)
  return `${s.slice(0, half)}…${s.slice(s.length - (max - 1 - half))}`
}

/** §8.14 in the demo: which stand-in thumbnail a file gets, from its extension (components/ThumbArt.vue). */
export type Art = 'shot' | 'figure' | 'photo' | 'page' | 'code' | 'sheet'
const CODE_EXT = new Set(['swift', 'py', 'ts', 'tsx', 'js', 'lua', 'rs', 'go', 'c', 'h', 'cpp', 'm', 'sh', 'zsh', 'html', 'css', 'json', 'yaml', 'yml', 'toml', 'ipynb', 'conf'])
const PAGE_EXT = new Set(['pdf', 'docx', 'md', 'txt', 'log', 'key'])

/** Which picture a file gets, or null for none (folders, apps, unknown types keep their icon). */
export function artOf(item: Item): Art | null {
  if (item.kind !== 'file') return null
  const name = nameOf(item.path)
  const dot = name.lastIndexOf('.')
  const ext = dot > 0 ? name.slice(dot + 1).toLowerCase() : ''
  if (ext === 'png') return /^screen ?shot/i.test(name) ? 'shot' : 'figure'
  if (ext === 'heic' || ext === 'jpg' || ext === 'jpeg') return 'photo'
  if (PAGE_EXT.has(ext)) return 'page'
  if (CODE_EXT.has(ext)) return 'code'
  if (ext === 'xlsx' || ext === 'csv') return 'sheet'
  return null
}

