<script setup lang="ts">
/**
 * One small live exhibit: the same matcher as the panel, on the three or four sample rows the given
 * queries bring up. Rows that match are ranked with their matched characters in bold; rows that do
 * not match stay in the list, dimmed, so the reader sees what was left out. With `learn`, each row
 * has an Open button that records the activation under the typed query (§5.6), as ↩ does.
 */
import { computed, ref, shallowRef, triggerRef } from 'vue'
import { Index, record, type Frecency, type Item } from '../matcher.ts'
import { CLOCK, nameOf, parentOf, segments } from '../panel-util.ts'
import KindIcon from './KindIcon.vue'

const props = defineProps<{ index: Index | null; queries: string[]; learn?: boolean; rows?: number }>()

const query = ref(props.queries[0])
const fre = shallowRef<Frecency>(new Map())
const opened = ref<string | null>(null)

/** The rows: the top hits of each preset query in the whole sample, at most `rows` (default 4). */
const items = computed<Item[]>(() => {
  if (!props.index) return []
  const max = props.rows ?? 4
  const per = Math.ceil(max / props.queries.length)
  const seen = new Map<string, Item>()
  for (const q of props.queries) {
    let taken = 0
    for (const h of props.index.search(q, { limit: 8, now: CLOCK }).hits) {
      if (taken === per || seen.size === max) break
      if (!seen.has(h.item.path)) (seen.set(h.item.path, h.item), (taken += 1))
    }
  }
  return [...seen.values()]
})
const tiny = computed(() => new Index(items.value))

const shown = computed(() => {
  void fre.value
  const answer = tiny.value.search(query.value, { frecency: fre.value, now: CLOCK, limit: 10 })
  const hit = new Set(answer.hits.map((h) => h.item.path))
  const titleOf = (i: Item) => i.title ?? nameOf(i.path)
  return [
    ...answer.hits.map((h) => ({ item: h.item, title: h.title, matches: h.titleMatches, tier: h.tier, matched: true })),
    ...items.value.filter((i) => !hit.has(i.path)).map((i) => ({ item: i, title: titleOf(i), matches: [] as number[], tier: '', matched: false })),
  ]
})

function open(item: Item) {
  record(fre.value, item.path, query.value, CLOCK)
  triggerRef(fre)
  opened.value = item.title ?? nameOf(item.path)
}
function forget() {
  fre.value = new Map()
  opened.value = null
}
</script>

<template>
  <div class="exhibit">
    <div class="ex-field">
      <input v-model="query" type="text" :aria-label="`Query: try ${queries.join(' or ')}`" autocomplete="off" spellcheck="false" />
    </div>
    <div class="ex-presets">
      <button v-for="q in queries" :key="q" type="button" :aria-pressed="q === query" @click="query = q">{{ q }}</button>
      <button v-if="learn && fre.size > 0" type="button" class="forget" @click="forget">Forget</button>
    </div>
    <ol class="ex-rows" aria-live="polite">
      <li v-for="r in shown" :key="r.item.path" :class="{ off: !r.matched }" :data-tier="r.tier">
        <KindIcon :item="r.item" :title="r.title" :size="20" />
        <span class="ex-texts">
          <span class="ex-title"><template v-for="(s, k) in segments(r.title, r.matches)" :key="k"><b v-if="s.m">{{ s.t }}</b><template v-else>{{ s.t }}</template></template></span>
          <span class="ex-parent">{{ parentOf(r.item.path) }}</span>
        </span>
        <span v-if="r.tier === 'typo'" class="ex-tag">spelling corrected</span>
        <span v-else-if="r.tier === 'partial'" class="ex-tag">some words left out</span>
        <span v-else-if="!r.matched" class="ex-tag">no match</span>
        <button v-if="learn && r.matched" type="button" class="ex-open" @click="open(r.item)">Open</button>
      </li>
    </ol>
    <p v-if="learn" class="ex-note" role="status">{{ opened ? `Opened “${opened}” once under “${query}”.` : 'Open one, and see where it lands next time.' }}</p>
  </div>
</template>

<style scoped>
.exhibit { border: 1px solid var(--rule); border-radius: 12px; padding: 12px; background: var(--bg); }
.ex-field input {
  width: 100%;
  font: 15px var(--mono);
  color: var(--ink);
  background: var(--field);
  border: 0;
  border-radius: 8px;
  padding: 8px 10px;
}
.ex-presets { display: flex; flex-wrap: wrap; gap: 6px; margin: 8px 0 6px; }
.ex-presets button, .ex-open {
  font: 12.5px var(--mono);
  color: var(--ink-2);
  background: none;
  border: 1px solid var(--rule);
  border-radius: 6px;
  padding: 2px 8px;
  cursor: pointer;
}
.ex-presets button[aria-pressed='true'] { color: var(--ink); border-color: var(--accent); }
.ex-presets .forget { font-family: var(--sans); margin-left: auto; }
.ex-rows { list-style: none; margin: 0; padding: 0; }
.ex-rows li { display: flex; align-items: center; gap: 9px; padding: 6px 4px; border-top: 1px solid var(--rule); }
.ex-rows li:first-child { border-top: 0; }
.ex-rows li.off { opacity: 0.45; }
.ex-texts { flex: 1; min-width: 0; display: flex; flex-direction: column; line-height: 1.25; }
.ex-title { font-size: 13px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.ex-title b { font-weight: 700; }
.ex-parent { font-size: 11px; color: var(--ink-2); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.ex-tag { font-size: 11px; color: var(--ink-2); white-space: nowrap; }
.ex-open { font-family: var(--sans); }
.ex-note { font-size: 12.5px; color: var(--ink-2); margin: 6px 4px 0; }
</style>
