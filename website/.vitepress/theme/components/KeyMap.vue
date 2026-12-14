<script setup lang="ts">
/**
 * The §8.4 key table as a key map: every binding from data/product.json (read from KeyMap.action in
 * app/Sources/SeekShell/Keys.swift by scripts/extract.mjs), grouped; hovering or focusing a key
 * shows what it does. Nothing here is typed by hand.
 */
import { computed, ref } from 'vue'
import product from '../../../data/product.json'

const groups = computed(() => {
  const out = new Map<string, typeof product.keys>()
  for (const k of product.keys) out.set(k.group, [...(out.get(k.group) ?? []), k])
  return [...out]
})
const active = ref(product.keys.find((k) => k.action === 'toggleMenu') ?? product.keys[0])
</script>

<template>
  <div class="keymap">
    <div class="groups">
      <div v-for="[name, keys] in groups" :key="name" class="group">
        <h3>{{ name }}</h3>
        <div class="caps">
          <button
            v-for="k in keys"
            :key="k.keys"
            type="button"
            class="cap"
            :aria-pressed="active.keys === k.keys"
            :aria-describedby="active.keys === k.keys ? 'keymap-does' : undefined"
            @mouseenter="active = k"
            @focus="active = k"
            @click="active = k"
          >{{ k.keys }}</button>
        </div>
      </div>
    </div>
    <div id="keymap-does" class="does" aria-live="polite">
      <kbd class="big">{{ active.keys }}</kbd>
      <p>{{ active.does }}</p>
    </div>
  </div>
</template>

<style scoped>
.keymap { display: grid; grid-template-columns: minmax(0, 1.4fr) minmax(0, 1fr); gap: 2rem; margin-top: 1.8rem; align-items: start; }
.group h3 { font-size: 0.82rem; font-weight: 600; color: var(--ink-2); margin: 0 0 0.4rem; }
.group + .group { margin-top: 1.1rem; }
.caps { display: flex; flex-wrap: wrap; gap: 0.45rem; }
.cap {
  font: 0.95rem var(--mono);
  color: var(--ink);
  min-width: 2.6rem;
  padding: 0.35rem 0.7rem;
  background: var(--raised);
  border: 1px solid var(--rule);
  border-bottom-width: 2px;
  border-radius: 7px;
  cursor: pointer;
}
.cap[aria-pressed='true'] { border-color: var(--accent); color: var(--accent); }
.does { position: sticky; top: 1rem; background: var(--desk); border-radius: 14px; padding: 1.4rem 1.5rem; min-height: 9rem; }
.does .big { font-size: 1.4rem; padding: 0.2rem 0.7rem; }
.does p { margin: 0.9rem 0 0; }
@media (max-width: 760px) { .keymap { grid-template-columns: minmax(0, 1fr); } }
</style>
