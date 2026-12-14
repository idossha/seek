<script setup lang="ts">
// §10's bars beside the figures docs/BENCHMARKS.md records, for the manual. Both are read from the
// repository by scripts/extract.mjs; a figure re-measured there fails the build until re-extracted.
import product from '../../../data/product.json'
const s = product.speed
const all = s.latency.rows.find((r) => r.bucket === 'all')!
const rows = [
  { n: 1, measured: `p50 ${all.p50} ms, p95 ${all.p95} ms over ${all.queries} queries on ${s.latency.entries.toLocaleString('en-GB')} entries (idle, ${s.latency.date}). Missed when re-measured under heavy load: 3-character p50 ${s.loadedBucket3[0]}–${s.loadedBucket3[1]} ms; an idle re-run is owed.` },
  { n: 2, measured: `${Math.min(...s.launchMs)}–${Math.max(...s.launchMs)} ms from launch to the first answer on 1.2 million entries` },
  { n: 3, measured: `${s.walk.entries.toLocaleString('en-GB')} entries in ${s.walk.seconds} s` },
  { n: 4, measured: `Not measured end to end yet: the summon path up to the window, without drawing it, is p50 ${s.quietSummonMs.p50} ms, p95 ${s.quietSummonMs.p95} ms.` },
  { n: 5, measured: `${s.changeMs[0]}–${s.changeMs[1]} ms` },
  { n: 6, measured: `${s.idleCpuPercent} %` },
  { n: 7, measured: `${s.footprintMB.afterWalk} MB after a walk of ${s.walk.entries.toLocaleString('en-GB')} entries; ${s.footprintMB.at1200k[0]}–${s.footprintMB.at1200k[1]} MB at 1.2 million` },
]
</script>

<template>
  <div class="table-wrap">
    <table>
      <thead><tr><th>What</th><th>Bar</th><th>Measured</th></tr></thead>
      <tbody><tr v-for="r in rows" :key="r.n"><td>{{ s.bars[r.n].metric }}</td><td>{{ s.bars[r.n].bar }}</td><td>{{ r.measured }}</td></tr></tbody>
    </table>
  </div>
</template>
