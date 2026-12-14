<script setup lang="ts">
// A kind glyph for a row, as `--render` draws kind placeholders: the demo has no icons to load.
import { computed } from 'vue'
import type { Item } from '../matcher.ts'
import { nameOf } from '../panel-util.ts'

const props = defineProps<{ item: Item; title: string; size?: number }>()
const ext = computed(() => {
  const n = nameOf(props.item.path)
  const dot = n.lastIndexOf('.')
  return dot > 0 ? n.slice(dot + 1, dot + 5).toUpperCase() : ''
})
</script>

<template>
  <svg class="kind-icon" :width="size ?? 24" :height="size ?? 24" viewBox="0 0 24 24" aria-hidden="true">
    <template v-if="item.kind === 'app'">
      <rect x="2" y="2" width="20" height="20" rx="5.5" class="app-tile" />
      <text x="12" y="16" text-anchor="middle" class="app-letter">{{ title.slice(0, 1) }}</text>
    </template>
    <template v-else-if="item.kind === 'directory'">
      <path d="M2.5 6.5a2 2 0 0 1 2-2h4.6l2 2h8.4a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2h-15a2 2 0 0 1-2-2z" class="folder" />
      <path d="M2.5 9h19" class="folder-line" />
    </template>
    <template v-else>
      <path d="M6 2.5h8l5 5v13a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1v-17a1 1 0 0 1 1-1z" class="page" />
      <path d="M14 2.5v5h5" class="page-fold" />
      <text v-if="ext" x="12" y="18" text-anchor="middle" class="page-ext">{{ ext }}</text>
    </template>
  </svg>
</template>

<style scoped>
.kind-icon { flex: none; display: block; }
.app-tile { fill: color-mix(in srgb, var(--ink) 12%, transparent); stroke: color-mix(in srgb, var(--ink) 18%, transparent); stroke-width: 0.6; }
.app-letter { font: 600 10.5px var(--sans); fill: var(--ink); }
.folder { fill: #6aaef0; }
.folder-line { stroke: #4b93dc; stroke-width: 0.8; fill: none; }
.page { fill: var(--raised); stroke: color-mix(in srgb, var(--ink) 35%, transparent); stroke-width: 0.9; }
.page-fold { fill: none; stroke: color-mix(in srgb, var(--ink) 35%, transparent); stroke-width: 0.9; }
.page-ext { font: 700 4.6px var(--sans); fill: var(--ink-2); letter-spacing: 0.02em; }
</style>
