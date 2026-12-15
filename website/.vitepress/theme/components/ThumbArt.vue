<script setup lang="ts">
/**
 * The demo's stand-in for a Quick Look thumbnail (docs/ARCHITECTURE.md §8.14). The sample's files are
 * invented and have no contents, so this draws a picture of the kind of file from its name alone —
 * a screenshot, a figure, a photo, a page, source code or a sheet — seeded by the path, so the same
 * file always gets the same picture. The app asks Quick Look and never draws its own.
 */
import { computed } from 'vue'
import type { Item } from '../matcher.ts'
import { artOf } from '../panel-util.ts'

const props = defineProps<{ item: Item }>()

/** A small seeded generator (mulberry32 over an FNV-1a hash of the path). */
function rng(seed: string) {
  let h = 2166136261
  for (let i = 0; i < seed.length; i += 1) h = Math.imul(h ^ seed.charCodeAt(i), 16777619)
  let a = h >>> 0
  return () => {
    a = (a + 0x6d2b79f5) | 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

const art = computed(() => artOf(props.item))
const portrait = computed(() => art.value === 'page')
const w = computed(() => (portrait.value ? 120 : 220))
const h = computed(() => (portrait.value ? 160 : 140))

const pic = computed(() => {
  const r = rng(props.item.path)
  const hue = Math.floor(r() * 360)
  const n = (lo: number, hi: number) => lo + r() * (hi - lo)
  switch (art.value) {
    case 'shot':
      return {
        hue,
        blocks: Array.from({ length: 5 }, (_, i) => ({ x: 62, y: 30 + i * 21, w: n(60, 140), h: 12 })),
        side: Array.from({ length: 6 }, (_, i) => ({ y: 30 + i * 16, w: n(26, 42) })),
      }
    case 'figure': {
      const bars = r() < 0.5
      const k = bars ? 7 : 12
      const ys = Array.from({ length: k }, () => n(20, 100))
      return { hue, bars, ys, ys2: ys.map((y) => Math.max(14, Math.min(108, y + n(-25, 25)))) }
    }
    case 'photo':
      return { hue: 190 + n(-20, 30), sun: { x: n(40, 180), y: n(24, 56) }, hill: [n(70, 100), n(60, 95), n(75, 105)], hill2: [n(95, 115), n(90, 120)] }
    case 'page':
      return {
        hue,
        lines: Array.from({ length: 14 }, (_, i) => ({ y: 46 + i * 7.5, w: i % 5 === 4 ? n(30, 60) : n(78, 96) })),
        figure: r() < 0.5,
      }
    case 'code':
      return {
        lines: Array.from({ length: 11 }, (_, i) => ({
          y: 18 + i * 10.5,
          x: 26 + Math.floor(n(0, 3)) * 10,
          parts: Array.from({ length: 1 + Math.floor(n(1, 4)) }, () => ({ w: n(10, 44), c: Math.floor(n(0, 4)) })),
        })),
      }
    case 'sheet':
      return { hue: 140, cells: Array.from({ length: 6 * 5 }, () => n(0.35, 1)) }
    default:
      return null
  }
})
const CODE_COLOURS = ['#ff8a92', '#f2c66d', '#8fc9ff', '#b6e3a0']
</script>

<template>
  <svg v-if="art && pic" class="thumb" :class="art" :width="w" :height="h" :viewBox="`0 0 ${w} ${h}`" role="img" :aria-label="`Thumbnail: ${art}`" :data-art="art">
    <!-- a window screenshot: title bar, sidebar, content blocks -->
    <template v-if="art === 'shot'">
      <rect width="220" height="140" rx="6" :fill="`hsl(${pic.hue} 30% 92%)`" />
      <rect width="220" height="18" rx="6" :fill="`hsl(${pic.hue} 20% 82%)`" />
      <circle cx="10" cy="9" r="3" fill="#ff5f57" /><circle cx="20" cy="9" r="3" fill="#febc2e" /><circle cx="30" cy="9" r="3" fill="#28c840" />
      <rect y="18" width="52" height="122" :fill="`hsl(${pic.hue} 25% 86%)`" />
      <rect v-for="(s, i) in pic.side" :key="`s${i}`" x="8" :y="s.y" :width="s.w" height="6" rx="3" :fill="`hsl(${pic.hue} 15% 65%)`" />
      <rect v-for="(b, i) in pic.blocks" :key="`b${i}`" :x="b.x" :y="b.y" :width="b.w" :height="b.h" rx="3" :fill="i === 0 ? `hsl(${pic.hue} 60% 50%)` : `hsl(${pic.hue} 10% 75%)`" />
    </template>
    <!-- a figure: axes and bars or two lines -->
    <template v-else-if="art === 'figure'">
      <rect width="220" height="140" rx="4" fill="#fff" />
      <path d="M24 12V116H210" fill="none" stroke="#555" stroke-width="1.2" />
      <template v-if="pic.bars">
        <rect v-for="(y, i) in pic.ys" :key="i" :x="32 + i * 25" :y="116 - y" width="16" :height="y" :fill="`hsl(${pic.hue} 55% 48%)`" />
      </template>
      <template v-else>
        <polyline :points="pic.ys.map((y, i) => `${28 + i * 16},${116 - y}`).join(' ')" fill="none" :stroke="`hsl(${pic.hue} 65% 45%)`" stroke-width="2" />
        <polyline :points="pic.ys2.map((y, i) => `${28 + i * 16},${116 - y}`).join(' ')" fill="none" :stroke="`hsl(${(pic.hue + 160) % 360} 55% 50%)`" stroke-width="2" stroke-dasharray="4 3" />
      </template>
      <rect x="60" y="124" width="100" height="5" rx="2.5" fill="#bbb" />
    </template>
    <!-- a photo: sky, sun, two ranges of hills -->
    <template v-else-if="art === 'photo'">
      <defs>
        <linearGradient :id="`sky${pic.hue.toFixed(0)}`" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" :stop-color="`hsl(${pic.hue} 70% 62%)`" /><stop offset="1" :stop-color="`hsl(${pic.hue - 160} 80% 85%)`" />
        </linearGradient>
      </defs>
      <rect width="220" height="140" rx="4" :fill="`url(#sky${pic.hue.toFixed(0)})`" />
      <circle :cx="pic.sun.x" :cy="pic.sun.y" r="13" fill="#fff4c9" />
      <path :d="`M0 ${pic.hill[0]} Q60 ${pic.hill[1] - 30} 110 ${pic.hill[1]} T220 ${pic.hill[2]} V140 H0Z`" fill="#5d7f5a" />
      <path :d="`M0 ${pic.hill2[0]} Q90 ${pic.hill2[1] - 25} 220 ${pic.hill2[1]} V140 H0Z`" fill="#3f5e40" />
    </template>
    <!-- a page: title, text lines, sometimes a figure -->
    <template v-else-if="art === 'page'">
      <rect x="0.5" y="0.5" width="119" height="159" rx="3" fill="#fff" stroke="#d7d0cc" />
      <rect x="14" y="16" width="70" height="7" rx="2" fill="#333" />
      <rect x="14" y="28" width="46" height="4" rx="2" fill="#999" />
      <template v-for="(l, i) in pic.lines" :key="i">
        <rect v-if="!(pic.figure && i >= 5 && i <= 9)" x="14" :y="l.y" :width="l.w" height="3" rx="1.5" fill="#c4bdb9" />
      </template>
      <rect v-if="pic.figure" x="14" y="83" width="92" height="34" rx="2" :fill="`hsl(${pic.hue} 45% 82%)`" />
    </template>
    <!-- source code: an editor with gutter and coloured tokens -->
    <template v-else-if="art === 'code'">
      <rect width="220" height="140" rx="6" fill="#241a1b" />
      <rect width="18" height="140" rx="6" fill="#2e2223" />
      <template v-for="(l, i) in pic.lines" :key="i">
        <rect x="6" :y="l.y" width="6" height="3" rx="1" fill="#5b4a4b" />
        <template v-for="(p, j) in l.parts" :key="j">
          <rect :x="l.x + l.parts.slice(0, j).reduce((s, q) => s + q.w + 4, 0)" :y="l.y" :width="p.w" height="4" rx="2" :fill="CODE_COLOURS[p.c]" />
        </template>
      </template>
    </template>
    <!-- a sheet: a header row and a grid -->
    <template v-else-if="art === 'sheet'">
      <rect width="220" height="140" rx="4" fill="#fff" />
      <rect width="220" height="20" rx="4" fill="#2f7d4f" />
      <template v-for="(v, i) in pic.cells" :key="i">
        <rect :x="8 + (i % 6) * 34" :y="28 + Math.floor(i / 6) * 22" :width="28 * v" height="6" rx="2" fill="#9cb8a6" />
      </template>
      <path v-for="k in 5" :key="`r${k}`" :d="`M0 ${20 + k * 22}H220`" stroke="#e3e3e3" />
    </template>
  </svg>
</template>

<style scoped>
.thumb { display: block; max-width: 100%; height: auto; border-radius: 6px; box-shadow: 0 1px 2px rgba(0, 0, 0, 0.18), 0 6px 18px -8px rgba(0, 0, 0, 0.35); }
.thumb.page { border-radius: 3px; }
</style>
