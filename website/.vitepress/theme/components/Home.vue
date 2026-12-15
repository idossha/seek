<script setup lang="ts">
/**
 * The landing page: the working panel, three claims and how to get it. Every claim is sourced in a
 * comment beside it (a contract section or data/product.json, which scripts/extract.mjs reads from
 * the repository); the speed figure is never typed here. Detail lives in the manual.
 */
import { onMounted, ref, shallowRef } from 'vue'
import { withBase } from 'vitepress'
import { Index } from '../matcher.ts'
import product from '../../../data/product.json'
import DemoPanel from './DemoPanel.vue'
import Mark from './Mark.vue'

const index = shallowRef<Index | null>(null)
const count = ref(0)
const failed = ref(false)
const panel = ref<InstanceType<typeof DemoPanel> | null>(null)

onMounted(async () => {
  try {
    const res = await fetch(withBase('/data/sample.json'))
    const sample = await res.json()
    count.value = sample.count
    index.value = new Index(sample.items)
  } catch {
    failed.value = true
  }
})

// Each example demonstrates one behaviour; the engine's own answer for each is in
// tests/fixtures/engine-top.json, and tests/unit/agreement.test.ts holds the demo to it.
const examples = [
  { q: '2018 tavrin', what: 'words in any order' }, // §5.1
  { q: 'tarvin', what: 'a typo' }, // §5.3
  { q: 'dorrfeld', what: 'no accent needed' }, // §3
  { q: 'vsc', what: 'initials' }, // §5.2 word starts
]
// What the panel does beyond ranking: each search lands on a row that shows it (§8.14 thumbnails,
// §8.15 folder scope); dragging is said in words, since it needs the pointer (§8.19).
const shows = [
  { q: 'screenshot 2024', what: 'a thumbnail' },
  { q: 'fig1 phosphorus', what: 'a figure' },
  { q: 'seabirds feedback', what: 'a document' },
  { q: 'reference library', what: 'then Tab into it' },
]
function tryQuery(q: string) {
  panel.value?.setQuery(q)
  panel.value?.focus()
}

const latency = product.speed.latency
const all = latency.rows.find((r) => r.bucket === 'all')!
const fmt = (n: number) => n.toLocaleString('en-GB')
</script>

<template>
  <header class="top">
    <a class="wordmark" :href="withBase('/')"><Mark />Seek</a>
    <nav aria-label="Site">
      <a :href="withBase('/docs/install')">Docs</a>
    </nav>
  </header>

  <main id="content" class="home-main">
    <div class="hero">
      <!-- README line 3; ARCHITECTURE §1 non-goals -->
      <h1>Find any app, file or folder on your Mac by typing a little of its name.</h1>
      <p class="lede">Seek is a keyboard launcher for macOS. It searches your home folder as you type, and does nothing else.</p>
    </div>

    <DemoPanel ref="panel" :index="index" :count="count" />
    <p class="note demo-note">
      <template v-if="failed">The sample index did not load, so the panel above is empty.</template>
      <template v-else>A working demo, in your browser, on {{ fmt(count || 3070) }} invented files, folders and apps. Its thumbnails are drawn from the name; the app asks Quick Look.</template>
    </p>
    <div class="examples" aria-label="Example searches">
      <span class="group">Find</span>
      <button v-for="e in examples" :key="e.q" type="button" @click="tryQuery(e.q)">
        <code>{{ e.q }}</code><span>{{ e.what }}</span>
      </button>
    </div>
    <div class="examples" aria-label="Example previews">
      <span class="group">See</span>
      <button v-for="e in shows" :key="e.q" type="button" @click="tryQuery(e.q)">
        <code>{{ e.q }}</code><span>{{ e.what }}</span>
      </button>
    </div>

    <div class="features">
      <div>
        <h2>Forgiving</h2>
        <!-- §5.1 order, §5.3 typo tier, §3 fold, §5.6 learning -->
        <p>Words in any order, a typo, a missing accent: it still finds it, and it learns what you open.</p>
        <a :href="withBase('/docs/search')">How to search</a>
      </div>
      <div>
        <h2>Fast</h2>
        <!-- docs/BENCHMARKS.md through data/product.json; §10 #1 -->
        <p>A typical search takes {{ all.p50 }} ms across {{ fmt(latency.entries) }} entries. Measured, not estimated.</p>
        <a :href="withBase('/docs/how-it-works#speed')">How it is measured</a>
      </div>
      <div>
        <h2>Private</h2>
        <!-- no networking API in core/Sources or app/Sources; §6.2 names only -->
        <p>No network code, no account, no telemetry. It reads file names, never what is inside.</p>
        <a :href="withBase('/docs/privacy')">What it stores</a>
      </div>
    </div>

    <section aria-labelledby="get" class="get">
      <h2 id="get">Get it</h2>
      <!-- README Install; §1 Platform; .github/workflows/ci.yml Xcode version -->
      <p class="lead">Built from source for now, on macOS 14 or later with Apple silicon and Xcode 26.3.</p>
      <pre><code>scripts/install.sh</code></pre>
      <p><a :href="withBase('/docs/install')">Install, step by step</a></p>
    </section>
  </main>

  <footer class="foot">
    <span>Seek, a keyboard launcher for macOS.</span>
    <span>Every name in the demo is invented.</span>
  </footer>
</template>

<style scoped>
.demo-note { text-align: center; margin: 1rem auto 0.6rem; }
.examples { display: flex; flex-wrap: wrap; justify-content: center; align-items: center; gap: 0.5rem; max-width: 56rem; margin: 0 auto 0.5rem; }
.examples .group { font-size: 0.75rem; font-weight: 700; letter-spacing: 0.06em; text-transform: uppercase; color: var(--accent); min-width: 2.6rem; text-align: right; }
.examples button {
  display: inline-flex;
  align-items: baseline;
  gap: 0.5rem;
  font: inherit;
  font-size: 0.88rem;
  color: var(--ink-2);
  background: none;
  border: 1px solid var(--rule);
  border-radius: 999px;
  padding: 0.3rem 0.8rem;
  cursor: pointer;
}
.examples button:hover { border-color: var(--accent); }
.examples code { background: none; padding: 0; color: var(--ink); }
</style>
