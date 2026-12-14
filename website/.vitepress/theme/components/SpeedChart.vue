<script setup lang="ts">
/**
 * §10 #1 by query length: p50 and p95 per bucket of the last idle run in docs/BENCHMARKS.md
 * (read by scripts/extract.mjs), against the two bars. One row per bucket, a line from p50 to p95,
 * a shared millisecond axis from 0 to the p95 bar. The numbers are printed beside the marks, so the
 * chart is readable without colour; the table under it (visually hidden) carries the same rows.
 */
import product from '../../../data/product.json'

const s = product.speed.latency
const rows = s.rows.filter((r) => r.bucket !== 'all')
const MAX = 25
const W = 560
const L = 92
const x = (ms: number) => L + (ms / MAX) * (W - L - 70)
const label = (b: string) => (b === '1' ? '1 character' : /^\d$/.test(b) ? `${b} characters` : `${b.replace('-', '–')} characters`)
</script>

<template>
  <figure class="speed-chart">
    <svg :viewBox="`0 0 ${W} ${rows.length * 30 + 40}`" role="img" aria-label="Search latency by query length, p50 and p95 in milliseconds, all under the bars">
      <line :x1="x(8)" :x2="x(8)" y1="6" :y2="rows.length * 30 + 10" class="bar-line" />
      <line :x1="x(25)" :x2="x(25)" y1="6" :y2="rows.length * 30 + 10" class="bar-line" />
      <text :x="x(8)" :y="rows.length * 30 + 26" class="axis" text-anchor="middle">8 ms (p50 bar)</text>
      <text :x="x(25)" :y="rows.length * 30 + 26" class="axis" text-anchor="middle">25 ms (p95 bar)</text>
      <text :x="x(0)" :y="rows.length * 30 + 26" class="axis" text-anchor="middle">0</text>
      <g v-for="(r, i) in rows" :key="r.bucket" :transform="`translate(0 ${i * 30 + 20})`">
        <text x="0" y="4" class="row-label">{{ label(r.bucket) }}</text>
        <line :x1="x(r.p50)" :x2="x(r.p95)" y1="0" y2="0" class="span" />
        <circle :cx="x(r.p50)" cy="0" r="4.5" class="p50" />
        <circle :cx="x(r.p95)" cy="0" r="4.5" class="p95" />
        <text :x="x(r.p95) + 9" y="4" class="val">{{ r.p50 }} / {{ r.p95 }}</text>
      </g>
    </svg>
    <figcaption>
      Filled dot p50, ring p95, in milliseconds; {{ s.rows.find((r) => r.bucket === 'all')!.queries }} queries × {{ s.repsPerQuery }} timed runs on {{ s.entries.toLocaleString('en-GB') }} entries, idle machine, {{ s.date }}.
    </figcaption>
    <table class="sr-only">
      <thead><tr><th>Query length</th><th>Queries</th><th>p50 ms</th><th>p95 ms</th><th>max ms</th></tr></thead>
      <tbody><tr v-for="r in s.rows" :key="r.bucket"><td>{{ r.bucket }}</td><td>{{ r.queries }}</td><td>{{ r.p50 }}</td><td>{{ r.p95 }}</td><td>{{ r.max }}</td></tr></tbody>
    </table>
  </figure>
</template>

<style scoped>
.speed-chart { margin: 1.5rem 0 0; max-width: 560px; }
svg { width: 100%; height: auto; display: block; }
.bar-line { stroke: var(--ink-2); stroke-dasharray: 3 3; stroke-width: 1; }
.axis, .val { font: 11px var(--sans); fill: var(--ink-2); font-variant-numeric: tabular-nums; }
.row-label { font: 12px var(--sans); fill: var(--ink); }
.span { stroke: var(--accent); stroke-width: 2; }
.p50 { fill: var(--accent); }
.p95 { fill: var(--bg); stroke: var(--accent); stroke-width: 2; }
figcaption { font-size: 0.85rem; color: var(--ink-2); margin-top: 0.5rem; }
.sr-only { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }
</style>
