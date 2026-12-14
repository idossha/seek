/**
 * The demo panel's matcher: a compact port of Seek's §5 rules (docs/ARCHITECTURE.md §3, §5) for the
 * sample index the website ships (`public/data/sample.json`, written by `scripts/export-sample.sh`
 * through `seek-cli sample`).
 *
 * It follows `core/Sources/SeekCore/Matcher.swift` and the merge in `Engine.swift` rule by rule — the
 * same score table, structural floor, typo tier, short-token rule (§5.10), specificity (§5.11), kind
 * bonus (§5.5), frecency bonus and query-prefix learning (§5.6) and total order (§5.7) — and is
 * checked against the real engine on the same entries by `tests/unit/agreement.test.ts`.
 *
 * What it leaves out, on purpose (the demo searches a few thousand entries in a browser):
 *  - the bitmask prefilters and the parent table (speed only; each is a necessary condition, so
 *    dropping it changes no answer);
 *  - learning through a typo's correction (§5.6, `Corpus.correctedQuery`);
 *  - byte lengths: lengths are counted in UTF-16 units of the folded text. shortcut: equal to the
 *    engine's byte counts for any name that folds to ASCII (every name in the sample); a name that
 *    keeps non-ASCII letters after folding (Japanese, Cyrillic) would score slightly differently.
 *
 * Written in erasable TypeScript only, so `node --test` runs it without a build step.
 */

export type Kind = 'app' | 'directory' | 'file'
export type Tier = 'strict' | 'typo' | 'partial'

export interface Item {
  kind: Kind
  path: string
  /** an app's display name; absent for files and folders (the last path component) */
  title?: string
  mtime: number
}

export interface Hit {
  item: Item
  title: string
  /** UTF-16 offsets into `title` of the matched characters, ascending (§4) */
  titleMatches: number[]
  tier: Tier
  rank: number
}

export interface Answer {
  hits: Hit[]
  totalMatched: number
}

/** One remembered activation (§5.6, §7.2): count, last use (seconds), queries chosen under. */
export interface FrecencyEntry {
  count: number
  lastUsed: number
  queries: Record<string, number>
}
export type Frecency = Map<string, FrecencyEntry>

const NO = -Infinity
const STRICT_BASE = 300_000_000
const TYPO_BASE = 200_000_000
const APP_BONUS = 300
const LONG_NAME = 80
const SPECIFICITY = 400
const HALF_LIFE = 14 * 24 * 3600
const MAX_BONUS = 400

// ---------------------------------------------------------------------------------------------
// §3 fold, tokens, word starts

const isSep = (c: string | undefined) =>
  c === '/' || c === '_' || c === '-' || c === '.' || c === ' ' || c === '(' || c === '['
const MARK = /\p{M}/u
const MARKS = /\p{M}/gu
const UPPER = /\p{Lu}/u
const LOWER = /\p{Ll}/u

export interface Folded {
  text: string
  /** word start per folded unit (the engine keeps these for the first 64 bytes only) */
  ws: boolean[]
  /** folded unit → UTF-16 offset of the source character in the unfolded text */
  map: number[]
}

/** Canonical decomposition, combining marks removed, lowercased; word starts on the unfolded text. */
export function fold(src: string): Folded {
  let text = ''
  const ws: boolean[] = []
  const map: number[] = []
  let prevSep = true
  let prevLower = false
  let u16 = 0
  for (const ch of src) {
    const code = ch.codePointAt(0) ?? 0
    if (code < 0x80) {
      const upper = ch >= 'A' && ch <= 'Z'
      text += upper ? ch.toLowerCase() : ch
      ws.push(prevSep || (prevLower && upper))
      map.push(u16)
      prevSep = isSep(ch)
      prevLower = ch >= 'a' && ch <= 'z'
      u16 += 1
      continue
    }
    if (MARK.test(ch)) {
      // a combining mark folds to nothing and leaves the word state alone
      u16 += ch.length
      continue
    }
    const start = prevSep || (prevLower && UPPER.test(ch))
    const out = ch.toLowerCase().normalize('NFD').replace(MARKS, '')
    for (let k = 0; k < out.length; k += 1) {
      text += out[k]
      ws.push(k === 0 && start)
      map.push(u16)
    }
    prevSep = false
    prevLower = LOWER.test(ch)
    u16 += ch.length
  }
  return { text, ws, map }
}

export const tokens = (query: string): string[] =>
  query
    .split(/\s+/)
    .map((t) => fold(t).text)
    .filter((t) => t.length > 0)
    .slice(0, 32)

/** Folded tokens joined by one space, as the frecency file stores queries. */
export const normalize = (query: string) => tokens(query).join(' ')

// ---------------------------------------------------------------------------------------------
// The scored text: a name (word starts from the fold, first 64 units) or a parent (separators only)

interface Text {
  t: string
  ws: (p: number) => boolean
}

function nameText(f: Folded): Text {
  const t = f.text
  return { t, ws: (p) => p === 0 || (p < 64 && f.ws[p]) || isSep(t[p - 1]) }
}

function parentText(t: string): Text {
  return { t, ws: (p) => p === 0 || isSep(t[p - 1]) }
}

function nextWS(x: Text, p: number): number {
  let q = p + 1
  while (q < x.t.length && !x.ws(q)) q += 1
  return Math.min(q, x.t.length)
}

const isBoundary = (x: Text, p: number) => p >= x.t.length || isSep(x.t[p]) || x.ws(p)
const atNameStart = (x: Text, p: number) => p === 0 || (p === 1 && x.t[0] === '.')

// ---------------------------------------------------------------------------------------------
// Token scores (Matcher.swift `segment`, `short`, `chunked`, `typo`)

/**
 * Whole word 84–100 · word-start prefix 80 · chunks beginning every word 85 · initials 70 ·
 * word-start chunks 60 − 4 per extra chunk (≥ 36) · contiguous mid-word 50 · +15 at the name start.
 */
function segment(q: string, x: Text, name: boolean, pos: number[] | null): number {
  const m = q.length
  const T = x.t
  if (m > T.length) return NO
  let best = NO
  let bestAt = -1
  for (let i = T.indexOf(q); i >= 0; i = T.indexOf(q, i + 1)) {
    let sc = x.ws(i) ? (isBoundary(x, i + m) ? 80 + 4 * Math.min(m, 5) : 80) : 50
    if (name && atNameStart(x, i)) sc += 15
    if (sc > best) {
      best = sc
      bestAt = i
    }
  }
  if (best < 80 && m <= 64) {
    const c = chunked(q, x, name, best, pos)
    if (c !== NO) return c
  }
  if (best !== NO && pos) for (let k = 0; k < m; k += 1) pos.push(bestAt + k)
  return best
}

function short(q: string, x: Text, pos: number[] | null): number {
  const m = q.length
  const T = x.t
  const e = T.length
  let best = NO
  let at = -1
  let at2 = -1
  for (let p = nextWS(x, -1); p < e; p = nextWS(x, p)) {
    if (T[p] === q[0] && (m === 1 || (p + 1 < e && T[p + 1] === q[1]))) {
      let sc = isBoundary(x, p + m) ? 80 + 4 * m : 80
      if (atNameStart(x, p)) sc += 15
      if (sc > best) {
        best = sc
        at = p
        at2 = m === 2 ? p + 1 : -1
      }
    }
  }
  if (best === NO && m === 2) {
    // initials: both characters at word starts, in order
    outer: for (let p1 = nextWS(x, -1); p1 < e; p1 = nextWS(x, p1)) {
      if (T[p1] !== q[0]) continue
      for (let p2 = nextWS(x, p1); p2 < e; p2 = nextWS(x, p2)) {
        if (T[p2] === q[1]) {
          best = atNameStart(x, p1) ? 85 : 70
          at = p1
          at2 = p2
          break outer
        }
      }
    }
  }
  if (best !== NO && pos) {
    pos.push(at)
    if (at2 >= 0) pos.push(at2)
  }
  return best
}

/** The §5.2 structural floor: the fewest word-start chunks that spell `q`, or NO. */
function chunked(q: string, x: Text, name: boolean, minScore: number, pos: number[] | null): number {
  const T = x.t
  const e = T.length
  const m = q.length
  // cheap necessary conditions: q[0] begins a word, and q is a subsequence from there
  let p = nextWS(x, -1)
  while (p < e && T[p] !== q[0]) p = nextWS(x, p)
  if (p >= e) return NO
  let k = 0
  for (; p < e; p += 1) {
    if (T[p] === q[k]) {
      k += 1
      if (k === m) break
    }
  }
  if (k < m) return NO
  const ws: number[] = []
  for (let w = nextWS(x, -1); w < e && ws.length < 64; w = nextWS(x, w)) ws.push(w)
  const W = ws.length
  if (W === 0) return NO
  const memo = new Map<number, [number, number, number]>() // key → [count, chunk length, next word]
  const solve = (qi: number, w: number, prevOK: number): number => {
    const key = (qi * W + w) * 2 + prevOK
    const hit = memo.get(key)
    if (hit) return hit[0]
    let best = 100
    let bl = 0
    let bw = -1
    const p0 = ws[w]
    let maxL = 0
    while (qi + maxL < m && p0 + maxL < e && T[p0 + maxL] === q[qi + maxL]) maxL += 1
    for (let l = maxL; l >= 1; l -= 1) {
      const end = p0 + l
      const whole = isBoundary(x, end)
      const strong = l >= 3 || whole
      if (qi + l === m) {
        if (qi === 0 || strong || prevOK === 1) {
          best = 1
          bl = l
          bw = -1
          break
        }
      } else if ((l === 1 && prevOK === 1) || strong) {
        const nextOK = l === 1 || whole ? 1 : 0
        // an initial is followed by the very next word: initials name consecutive words
        const stop = l === 1 && !whole ? Math.min(W, w + 2) : W
        for (let w2 = w + 1; w2 < stop; w2 += 1) {
          if (ws[w2] >= end && T[ws[w2]] === q[qi + l]) {
            const c = solve(qi + l, w2, nextOK) + 1
            if (c < best) {
              best = c
              bl = l
              bw = w2
            }
          }
        }
      }
    }
    best = Math.min(best, 100)
    memo.set(key, [best, bl, bw])
    return best
  }
  let bestC = 100
  let bestW = -1
  for (let w = 0; w < W; w += 1) {
    if (T[ws[w]] !== q[0]) continue
    const c = solve(0, w, 1)
    if (c < bestC) {
      bestC = c
      bestW = w
    }
  }
  if (bestC >= 100) return NO
  let sc: number
  if (name && bestC === W) sc = 85
  else if (bestC === m) sc = 70
  else sc = Math.max(36, 60 - 4 * (bestC - 1))
  if (name && atNameStart(x, ws[bestW])) sc += 15
  if (sc <= minScore) return NO
  if (pos) {
    let qi = 0
    let w = bestW
    let prevOK = 1
    for (;;) {
      const [, l, next] = memo.get((qi * W + w) * 2 + prevOK) ?? [0, 0, -1]
      for (let j = 0; j < l; j += 1) pos.push(ws[w] + j)
      if (next < 0) break
      prevOK = l === 1 || isBoundary(x, ws[w] + l) ? 1 : 0
      qi += l
      w = next
    }
  }
  return sc
}

/** Damerau–Levenshtein ≤ 1, classified: 0 farther, 1 substitution, 2 insertion/deletion, 3 transposition, 4 equal. */
function editClass(a: string, b: string): number {
  if (a.length === b.length) {
    let i = 0
    while (i < a.length && a[i] === b[i]) i += 1
    if (i === a.length) return 4
    if (i + 1 < a.length && a[i] === b[i + 1] && a[i + 1] === b[i] && a.slice(i + 2) === b.slice(i + 2)) return 3
    return a.slice(i + 1) === b.slice(i + 1) ? 1 : 0
  }
  if (Math.abs(a.length - b.length) !== 1) return 0
  const [x, y] = a.length < b.length ? [a, b] : [b, a]
  let i = 0
  while (i < x.length && x[i] === y[i]) i += 1
  return x.slice(i) === y.slice(i + 1) ? 2 : 0
}

/** §5.3: a token of ≥ 4 characters against the name's words at edit distance 1. */
function typo(q: string, x: Text, pos: number[] | null): number {
  const m = q.length
  if (m < 4) return NO
  const T = x.t
  const e = T.length
  let best = NO
  let bestA = 0
  let bestL = 0
  let p = 0
  while (p < e) {
    if (isSep(T[p]) || !x.ws(p)) {
      p += 1
      continue
    }
    let q2 = p + 1
    while (q2 < e && !isSep(T[q2]) && !x.ws(q2)) q2 += 1
    const L = q2 - p
    let sc = NO
    let len = L
    const whole = Math.abs(L - m) <= 1 ? editClass(q, T.slice(p, q2)) : 0
    if (whole > 0) sc = 52 + 4 * whole
    else {
      for (let k = m - 1; k <= m + 1; k += 1) {
        if (k >= L) continue
        const c = editClass(q, T.slice(p, p + k))
        if (c > 0) {
          sc = 37 + 4 * c
          len = k
          break
        }
      }
    }
    if (sc !== NO) {
      if (atNameStart(x, p)) sc += 15
      if (sc > best) {
        best = sc
        bestA = p
        bestL = len
      }
    }
    p = q2
  }
  if (best !== NO && pos) for (let j = 0; j < bestL; j += 1) pos.push(bestA + j)
  return best
}

// ---------------------------------------------------------------------------------------------
// The index

interface Entry {
  item: Item
  title: string
  name: Text
  map: number[]
  kind: 0 | 1 | 2
  depth: number
  flags: number
  parent: number
  pathBytes: number
  words: number
}

const encoder = new TextEncoder()

/** Words of the folded name (§5.11): word starts that are not separators, a file's extension excluded. */
function nameWords(x: Text, kind: number): number {
  let n = 0
  let lastDot = -1
  for (let p = 0; p < x.t.length; p += 1) {
    if (x.t[p] === '.') lastDot = p
    if (!isSep(x.t[p]) && x.ws(p)) n += 1
  }
  const ext = x.t.length - lastDot - 1
  if (kind === 2 && lastDot > 0 && ext >= 1 && ext <= 8) n -= 1
  return Math.max(1, n)
}

export class Index {
  readonly items: Item[]
  private entries: Entry[]
  private parents: Text[] = []
  private parentCache = new Map<string, number>()

  constructor(items: Item[]) {
    this.items = items
    const parentIds = new Map<string, number>()
    this.entries = items.map((item) => {
      const path = item.path
      let nameStart = path.lastIndexOf('/') + 1
      if (path === '/') nameStart = 0
      const title = item.title ?? path.slice(nameStart)
      const f = fold(title)
      const parentRaw = path.slice(0, Math.max(1, nameStart - 1))
      let parent = parentIds.get(parentRaw)
      if (parent === undefined) {
        parent = this.parents.length
        parentIds.set(parentRaw, parent)
        this.parents.push(parentText(fold(parentRaw).text))
      }
      let depth = 0
      let flags = title[0] === '.' ? 1 : 0
      for (let k = 0; k < nameStart; k += 1) {
        if (path[k] !== '/') continue
        depth += 1
        if (k + 1 < nameStart && path[k + 1] === '.') flags |= 2
      }
      const kind = item.kind === 'app' ? 0 : item.kind === 'directory' ? 1 : 2
      const name = nameText(f)
      return {
        item,
        title,
        name,
        map: f.map,
        kind,
        depth: Math.min(depth, 255),
        flags,
        parent,
        pathBytes: encoder.encode(path).length,
        words: nameWords(name, kind),
      } satisfies Entry
    })
  }

  /** Strict match of token `q` against an entry: name first, then (unless positions are wanted) its parent. */
  private token(q: string, e: Entry, pos: number[] | null): { score: number; inName: boolean } {
    if (q.length <= 2) return { score: short(q, e.name, pos), inName: true }
    const sc = segment(q, e.name, true, pos)
    if (sc !== NO || pos) return { score: sc, inName: sc !== NO }
    const key = `${e.parent}\u0000${q}`
    let ps = this.parentCache.get(key)
    if (ps === undefined) {
      const raw = segment(q, this.parents[e.parent], false, null)
      ps = raw === NO ? NO : Math.trunc(raw / 3)
      this.parentCache.set(key, ps)
    }
    return { score: ps, inName: false }
  }

  /** The entry score in tenths of a point (Matcher.swift `adjust`). */
  private adjust(e: Entry, sum: number, nameChars: number, nameToks: number): number {
    const nameLen = Math.max(1, e.name.t.length)
    let s = 10 * sum + Math.trunc((60 * Math.min(nameChars, nameLen) * Math.min(nameChars, 4)) / (4 * nameLen))
    if (nameToks >= 2) s += Math.trunc((SPECIFICITY * Math.min(nameToks, e.words)) / e.words)
    if (e.kind !== 0) s -= 20 * Math.min(e.depth, 15)
    if (nameLen > LONG_NAME) s -= 10 * Math.min(30, Math.trunc((nameLen - LONG_NAME) / 4))
    if (e.flags & 1) s -= 150
    if (e.flags & 2) s -= 80
    s += e.kind === 0 ? APP_BONUS : e.kind === 1 ? 60 : 0
    return s
  }

  private dropped(e: Entry, toks: string[]): number {
    let matched = 0
    let chars = 0
    let sum = 0
    let longSum = 0
    let nameChars = 0
    let longNameChars = 0
    let nameToks = 0
    let longNameToks = 0
    let longMissing = false
    let anyLong = false
    toks.forEach((q, t) => {
      const long = q.length > 2
      if (long) anyLong = true
      const m = this.token(q, e, null)
      if (m.score === NO) {
        if (long) longMissing = true
        return
      }
      matched |= 1 << t
      chars += q.length
      if (m.inName) {
        nameChars += q.length
        nameToks += 1
      }
      sum += m.score
      if (long) {
        longSum += m.score
        if (m.inName) {
          longNameChars += q.length
          longNameToks += 1
        }
      }
    })
    const all = toks.length === 32 ? -1 : (1 << toks.length) - 1
    if (matched === 0 || matched === all) return NO
    // §5.10: missing only short tokens ranks first in the tier, and the short ones count for nothing
    if (anyLong && !longMissing) {
      const text = Math.min(Math.max(this.adjust(e, longSum, longNameChars, longNameToks) + 50_000, 0), 99_999)
      return 100 * 100_000 + text
    }
    const text = Math.min(Math.max(this.adjust(e, sum, nameChars, nameToks) + 50_000, 0), 99_999)
    return Math.min(chars, 99) * 100_000 + text
  }

  /** §5.1–5.4, §5.10: the tiers over `cands`, every per-corpus decision taken over all of them. */
  private passes(toks: string[], cands: Entry[]): { hits: { e: Entry; rank: number; tier: Tier }[]; typoSet: number } {
    const longSet = toks.reduce((s, q, t) => (q.length >= 4 ? s | (1 << t) : s), 0)
    let flags = 0
    const strict: { e: Entry; rank: number; tier: Tier }[] = []
    const partial: { e: Entry; rank: number; tier: Tier }[] = []
    for (const e of cands) {
      let all = true
      let shortMissing = false
      let anyLong = false
      let sum = 0
      let nameChars = 0
      let nameToks = 0
      toks.forEach((q, t) => {
        const isShort = q.length <= 2
        const bit = 1 << t
        // after a miss, only the §5.3 trigger flags still matter
        if (!all && (longSet & ~flags & bit) === 0) return
        if (!isShort) anyLong = true
        const m = this.token(q, e, null)
        if (m.score === NO) {
          if (isShort) shortMissing = true
          else all = false
          return
        }
        if (m.inName) {
          flags |= bit
          nameChars += q.length
          nameToks += 1
        }
        sum += m.score
      })
      if (!all) continue
      if (shortMissing) {
        if (anyLong) partial.push({ e, rank: this.dropped(e, toks), tier: 'partial' })
        continue
      }
      strict.push({ e, rank: STRICT_BASE + this.adjust(e, sum, nameChars, nameToks), tier: 'strict' })
    }
    let hits = strict
    const typoSet = strict.length === 0 ? longSet : longSet & ~flags
    if (typoSet !== 0) {
      for (const e of cands) {
        let used = false
        let sum = 0
        let nameChars = 0
        let nameToks = 0
        let ok = true
        for (let t = 0; t < toks.length && ok; t += 1) {
          let m = this.token(toks[t], e, null)
          if (m.score === NO) {
            if ((typoSet & (1 << t)) === 0) ok = false
            else {
              m = { score: typo(toks[t], e.name, null), inName: true }
              if (m.score === NO) ok = false
              else used = true
            }
          }
          if (!ok) break
          if (m.inName) {
            nameChars += toks[t].length
            nameToks += 1
          }
          sum += m.score
        }
        if (ok && used) hits.push({ e, rank: TYPO_BASE + this.adjust(e, sum, nameChars, nameToks), tier: 'typo' })
      }
    }
    if (hits.length === 0 && toks.length >= 2) {
      hits = []
      for (const e of cands) {
        const r = this.dropped(e, toks)
        if (r !== NO) hits.push({ e, rank: r, tier: 'partial' })
      }
      return { hits, typoSet: 0 }
    }
    return { hits: hits.concat(partial), typoSet }
  }

  private titleMatches(e: Entry, toks: string[], tier: Tier, typoSet: number): number[] {
    const rel = new Set<number>()
    toks.forEach((q, t) => {
      const pos: number[] = []
      let got = this.token(q, e, pos).score
      if (got === NO && tier === 'typo' && typoSet & (1 << t)) {
        pos.length = 0
        got = typo(q, e.name, pos)
      }
      if (got !== NO) for (const p of pos) rel.add(p)
    })
    return [...new Set([...rel].filter((p) => p >= 0 && p < e.map.length).map((p) => e.map[p]))].sort((a, b) => a - b)
  }

  /** §5.7 within a tier: rank, newer, shorter path (bytes), path order. */
  private static better(a: { e: Entry; rank: number }, b: { e: Entry; rank: number }): number {
    if (a.rank !== b.rank) return b.rank - a.rank
    if (a.e.item.mtime !== b.e.item.mtime) return b.e.item.mtime - a.e.item.mtime
    if (a.e.pathBytes !== b.e.pathBytes) return a.e.pathBytes - b.e.pathBytes
    return a.e.item.path < b.e.item.path ? -1 : a.e.item.path > b.e.item.path ? 1 : 0
  }

  /**
   * One query, as the Engine answers it: tiers, frecency bonus, the learned candidate first.
   * `scope` keeps entries strictly below a folder (§5.9); empty text with a scope lists the folder.
   */
  search(text: string, opts: { limit?: number; scope?: string; frecency?: Frecency; now?: number } = {}): Answer {
    const limit = opts.limit ?? 50
    const fre = opts.frecency ?? new Map()
    const now = opts.now ?? 1_800_000_000
    const toks = tokens(text)
    let cands = this.entries
    if (opts.scope !== undefined) {
      const prefix = opts.scope === '/' ? '/' : `${opts.scope}/`
      cands = cands.filter((e) => e.item.path.length > prefix.length && e.item.path.startsWith(prefix))
      if (toks.length === 0) return this.listing(cands, prefix, fre, now, limit)
    } else if (toks.length === 0) {
      return this.recents(fre, now, limit)
    }
    const { hits, typoSet } = this.passes(toks, cands)
    const tierOrder = { strict: 0, typo: 1, partial: 2 }
    for (const h of hits) h.rank += bonus(fre, h.e.item.path, now)
    const learned = learnedFor(fre, text, now)
    if (learned && !hits.some((h) => h.e.item.path === learned)) {
      // scored on its own when the passes did not reach its tier (§5.6)
      const own = cands.filter((e) => e.item.path === learned)
      const one = own.length > 0 ? this.passes(toks, own).hits[0] : undefined
      if (one) hits.push({ ...one, rank: one.rank + bonus(fre, learned, now) })
    }
    hits.sort((a, b) => tierOrder[a.tier] - tierOrder[b.tier] || Index.better(a, b))
    const at = learned ? hits.findIndex((h) => h.e.item.path === learned) : -1
    if (at > 0) hits.unshift(...hits.splice(at, 1))
    return {
      totalMatched: hits.length,
      hits: hits.slice(0, limit).map((h) => ({
        item: h.e.item,
        title: h.e.title,
        titleMatches: this.titleMatches(h.e, toks, h.tier, typoSet),
        tier: h.tier,
        rank: h.rank,
      })),
    }
  }

  /** §5.9 empty text: direct children, folders first, visible before hidden, frecency, newer, name. */
  private listing(cands: Entry[], prefix: string, fre: Frecency, now: number, limit: number): Answer {
    const direct = cands.filter((e) => !e.item.path.slice(prefix.length).includes('/'))
    const w = (e: Entry) => weight(fre.get(e.item.path), now)
    direct.sort(
      (a, b) =>
        Number(b.kind === 1) - Number(a.kind === 1) ||
        Number(a.title.startsWith('.')) - Number(b.title.startsWith('.')) ||
        w(b) - w(a) ||
        b.item.mtime - a.item.mtime ||
        (a.name.t < b.name.t ? -1 : a.name.t > b.name.t ? 1 : 0) ||
        (a.item.path < b.item.path ? -1 : 1),
    )
    return { totalMatched: direct.length, hits: direct.slice(0, limit).map((e) => plain(e)) }
  }

  /** §5.6 empty query: the most frecent items, apps first, each group by weight. */
  private recents(fre: Frecency, now: number, limit: number): Answer {
    const byPath = new Map(this.entries.map((e) => [e.item.path, e]))
    const ranked = [...fre.entries()]
      .filter(([p]) => byPath.has(p))
      .sort((a, b) => weight(b[1], now) - weight(a[1], now) || (a[0] < b[0] ? -1 : 1))
      .map(([p]) => byPath.get(p) as Entry)
    const ordered = ranked.filter((e) => e.kind === 0).concat(ranked.filter((e) => e.kind !== 0))
    return { totalMatched: ordered.length, hits: ordered.slice(0, limit).map((e) => plain(e)) }
  }
}

const plain = (e: Entry): Hit => ({ item: e.item, title: e.title, titleMatches: [], tier: 'strict', rank: 0 })

// ---------------------------------------------------------------------------------------------
// §5.6 frecency

export const weight = (f: FrecencyEntry | undefined, now: number) =>
  f ? f.count * Math.pow(0.5, Math.max(0, now - f.lastUsed) / HALF_LIFE) : 0

export function bonus(fre: Frecency, path: string, now: number): number {
  const f = fre.get(path)
  return f ? Math.min(MAX_BONUS, Math.floor(150 * Math.log2(1 + weight(f, now)))) : 0
}

/** The item whose recorded queries the typed query is a prefix of, weighted by count and age. */
export function learnedFor(fre: Frecency, query: string, now: number): string | undefined {
  const q = normalize(query)
  if (!q) return undefined
  let best: { path: string; score: number; last: number } | undefined
  for (const [path, f] of fre) {
    const n = Object.entries(f.queries).reduce((s, [k, v]) => (k.startsWith(q) ? s + v : s), 0)
    if (n === 0) continue
    const s = n * Math.pow(0.5, Math.max(0, now - f.lastUsed) / HALF_LIFE)
    if (best && (s < best.score || (s === best.score && (f.lastUsed < best.last || (f.lastUsed === best.last && path > best.path)))))
      continue
    best = { path, score: s, last: f.lastUsed }
  }
  return best?.path
}

/** Records an activation in memory (§7.2): count, last use, the normalised query. */
export function record(fre: Frecency, path: string, query: string, now: number): void {
  const f = fre.get(path) ?? { count: 0, lastUsed: 0, queries: {} }
  f.count += 1
  f.lastUsed = now
  const q = normalize(query)
  if (q) f.queries[q] = (f.queries[q] ?? 0) + 1
  fre.set(path, f)
}
