<script setup lang="ts">
// §7.3's config keys for the manual, from data/product.json (scripts/extract.mjs reads Config.swift).
import product from '../../../data/product.json'

/** Text with `backticks` cut into runs; `c` marks code. */
const runs = (s: string) => s.split(/(`[^`]+`)/).filter(Boolean).map((p) => ({ t: p.replace(/^`|`$/g, ''), c: p.startsWith('`') }))
/** A default that is a JSON value (a string, list or number) is code; a phrase is prose. */
const isValue = (s: string) => /^["[\d]/.test(s)
const rows = product.config.map((c) => ({
  ...c,
  def: isValue(c.default) ? [{ t: c.default, c: true }] : runs(c.default),
  mean: runs(c.meaning),
}))
</script>

<template>
  <div class="table-wrap">
    <table>
      <thead><tr><th>Key</th><th>Default</th><th>What it sets</th><th>Example</th></tr></thead>
      <tbody>
        <tr v-for="c in rows" :key="c.key">
          <td><code>{{ c.key }}</code></td>
          <td><template v-for="(p, i) in c.def" :key="i"><code v-if="p.c">{{ p.t }}</code><template v-else>{{ p.t }}</template></template></td>
          <td>
            <template v-for="(p, i) in c.mean" :key="i"><code v-if="p.c">{{ p.t }}</code><template v-else>{{ p.t }}</template></template>
            <template v-if="c.range"> From {{ c.range[0] }} to {{ c.range[1] }}.</template>
          </td>
          <td><code>{{ c.example }}</code></td>
        </tr>
      </tbody>
    </table>
  </div>
</template>
