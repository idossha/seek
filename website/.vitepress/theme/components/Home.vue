<script setup lang="ts">
/**
 * The landing page. Every claim on it is sourced in a comment beside it (a contract section, a
 * README section or data/product.json, which scripts/extract.mjs reads from the repository); the
 * numbers in "Fast, by measurement" are never typed here.
 */
import { onMounted, ref, shallowRef } from 'vue'
import { withBase } from 'vitepress'
import { Index } from '../matcher.ts'
import product from '../../../data/product.json'
import DemoPanel from './DemoPanel.vue'
import Exhibit from './Exhibit.vue'
import KeyMap from './KeyMap.vue'
import Diagram from './Diagram.vue'
import SpeedChart from './SpeedChart.vue'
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
  { q: 'tarvin', what: 'two letters swapped' }, // §5.3
  { q: 'dorrfeld', what: 'no accent needed' }, // §3
  { q: 'vsc', what: 'initials' }, // §5.2 word starts
  { q: 'sa', what: 'two letters, an app first' }, // §5.5, §5.8
  { q: 'halberg 2026', what: 'author and year' }, // §5.1, G-cases
]
function tryQuery(q: string) {
  panel.value?.setQuery(q)
  panel.value?.focus()
}

const sp = product.speed
const all = sp.latency.rows.find((r) => r.bucket === 'all')!
const fmt = (n: number) => n.toLocaleString('en-GB')
</script>

<template>
  <header class="top">
    <a class="wordmark" :href="withBase('/')"><Mark />Seek</a>
    <nav aria-label="Site">
      <a :href="withBase('/docs/start/install')">Docs</a>
      <a :href="withBase('/docs/understand/privacy')">Privacy</a>
    </nav>
  </header>

  <main id="content" class="home-main">
    <div class="hero">
      <!-- README line 3; ARCHITECTURE §1 non-goals -->
      <h1>Find any app, file or folder on your Mac by typing a little of its name.</h1>
      <p class="lede">Seek is a keyboard launcher for macOS. It searches your whole home folder as you type, ranks what you meant first, and does nothing else.</p>
    </div>

    <DemoPanel ref="panel" :index="index" :count="count" />
    <p class="note demo-note">
      <template v-if="failed">The sample index did not load, so the panel above is empty.</template>
      <template v-else>This is a working demo on a sample index of {{ fmt(count || 3070) }} invented files, folders and apps, in your browser. The app searches your whole Mac.</template>
    </p>
    <div class="examples" aria-label="Example searches">
      <button v-for="e in examples" :key="e.q" type="button" @click="tryQuery(e.q)">
        <code>{{ e.q }}</code><span>{{ e.what }}</span>
      </button>
    </div>

    <section aria-labelledby="finds">
      <h2 id="finds">What it finds</h2>
      <p class="lead">Applications, files and folders. That is the whole list.</p>
      <div class="kinds">
        <div>
          <svg viewBox="0 0 34 34" aria-hidden="true"><rect x="3" y="3" width="28" height="28" rx="8" fill="none" stroke="currentColor" stroke-width="1.6" /><path d="M11 22 17 10l6 12M13.2 18h7.6" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" /></svg>
          <h3>Applications</h3>
          <!-- §7.1: enumeration of the application folders, localised names -->
          <p>Everything in the application folders, under the name Finder shows, in your language.</p>
        </div>
        <div>
          <svg viewBox="0 0 34 34" aria-hidden="true"><path d="M9 3.5h11l7 7v19a1 1 0 0 1-1 1H9a1 1 0 0 1-1-1v-25a1 1 0 0 1 1-1z" fill="none" stroke="currentColor" stroke-width="1.6" /><path d="M20 3.5v7h7" fill="none" stroke="currentColor" stroke-width="1.6" /></svg>
          <h3>Files</h3>
          <!-- §6.1 default roots; §6.2 names only -->
          <p>Files under your home folder, iCloud Drive and cloud storage folders, found by name; contents are never read. Caches and build folders are left out by a stated list.</p>
        </div>
        <div>
          <svg viewBox="0 0 34 34" aria-hidden="true"><path d="M3.5 9.5a2.5 2.5 0 0 1 2.5-2.5h7l3 3h12a2.5 2.5 0 0 1 2.5 2.5v13a2.5 2.5 0 0 1-2.5 2.5H6a2.5 2.5 0 0 1-2.5-2.5z" fill="none" stroke="currentColor" stroke-width="1.6" /></svg>
          <h3>Folders</h3>
          <!-- §8.15 -->
          <p>Open one, or press <kbd>Tab</kbd> to search only inside it.</p>
        </div>
      </div>
      <!-- §1 Non-goals -->
      <p class="nots">No web search, calculator, clipboard history, snippets, window switching or plugins. Leaving them out keeps it fast and keeps the list of things that can go wrong short.</p>
    </section>

    <section aria-labelledby="type">
      <h2 id="type">Finds it the way you type it</h2>
      <p class="lead">Each box below runs the same matcher as the panel above, on a few rows. Type in it, or pick a query.</p>
      <div class="exhibits">
        <div>
          <h3>Words in any order</h3>
          <!-- §5.1: tokens are order-independent -->
          <p>Type the year first or the name first; the order of your words does not matter.</p>
          <Exhibit :index="index" :queries="['2018 tavrin', 'tavrin reef']" />
        </div>
        <div>
          <h3>A typo is forgiven</h3>
          <!-- §5.3: one edit for tokens of four or more characters, ranked below exact matches -->
          <p>One wrong, missing or swapped letter in a word of four or more still finds it, ranked below exact matches.</p>
          <Exhibit :index="index" :queries="['tarvin', 'tavrin']" />
        </div>
        <div>
          <h3>Accents are optional</h3>
          <!-- §3 fold: NFD, marks removed, lower case -->
          <p>Type <code>dorrfeld</code> and <code>Dörrfeld</code> is found, however the name is stored on disk.</p>
          <Exhibit :index="index" :queries="['dorrfeld', 'dörrfeld']" />
        </div>
        <div>
          <h3>It learns what you open</h3>
          <!-- §5.6: frecency bonus and the query it was opened for (K-2-cold, K-2) -->
          <p>Open a result once and it rises for that search, and for the start of it, next time.</p>
          <Exhibit :index="index" :queries="['brask 2025']" :rows="3" learn />
        </div>
      </div>
    </section>

    <section aria-labelledby="fast">
      <h2 id="fast">Fast, by measurement</h2>
      <p class="lead">Every speed target has a bar in the design and a measured figure, from a release build on an {{ sp.machine }}.</p>
      <div class="figures">
        <div class="figure">
          <div class="n">{{ all.p50 }}<small>ms</small></div>
          <div class="what">typical search in a {{ fmt(sp.latency.entries) }}-entry test index</div>
          <div class="bar">p95 {{ all.p95 }} ms · bar 8 ms and 25 ms</div>
        </div>
        <div class="figure">
          <div class="n">{{ Math.max(...sp.launchMs) }}<small>ms</small></div>
          <div class="what">from launch to the first answer</div>
          <div class="bar">from the saved index · bar 300 ms</div>
        </div>
        <div class="figure">
          <div class="n">{{ sp.walk.seconds }}<small>s</small></div>
          <div class="what">to index {{ fmt(sp.walk.entries) }} entries from scratch</div>
          <div class="bar">bar 10 s</div>
        </div>
        <div class="figure">
          <div class="n">{{ sp.changeMs[1] }}<small>ms</small></div>
          <div class="what">at most, from a new file to finding it</div>
          <div class="bar">bar 2 s</div>
        </div>
        <div class="figure">
          <div class="n">{{ sp.idleCpuPercent }}<small>%</small></div>
          <div class="what">CPU while waiting, panel hidden</div>
          <div class="bar">bar 0.5 %</div>
        </div>
        <div class="figure">
          <div class="n">{{ sp.footprintMB.afterWalk }}<small>MB</small></div>
          <div class="what">memory after indexing {{ fmt(sp.walk.entries) }} entries</div>
          <div class="bar">{{ sp.footprintMB.at1200k[1] }} MB at 1.2 million · bar 250 MB</div>
        </div>
      </div>
      <SpeedChart />
      <p class="note">
        Those search times are from an idle machine on {{ sp.latency.date }}. Measured again under heavy load the next day, three-letter searches took {{ sp.loadedBucket3[0] }}–{{ sp.loadedBucket3[1] }} ms at the median, just over the 8 ms bar; that bar is not claimed again until an idle re-run.
        The time from the hotkey to a visible panel has a 50 ms bar and is not yet measured end to end.
        <a :href="withBase('/docs/understand/speed')">How it is measured</a>.
      </p>
    </section>

    <section aria-labelledby="fits">
      <h2 id="fits">How it fits together</h2>
      <p class="lead">One walk of your folders, kept current by the system's change events. Every search runs in memory.</p>
      <Diagram />
      <p class="note">The index is saved to disk, so after the first launch files are searchable at once. <a :href="withBase('/docs/understand/ranking')">How ranking works</a>.</p>
    </section>

    <section aria-labelledby="keys">
      <h2 id="keys">Keyboard</h2>
      <!-- §8.4; the bindings are read from app/Sources/SeekShell/Keys.swift -->
      <p class="lead">Everything has a key. Point at one, or Tab through them, to see what it does.</p>
      <KeyMap />
    </section>

    <section aria-labelledby="private">
      <h2 id="private">Private by construction</h2>
      <ul>
        <!-- no networking API in core/Sources or app/Sources (checked by grep for the report) -->
        <li><strong>Nothing leaves your Mac.</strong> Seek has no network code: no telemetry, no update check, no account.</li>
        <!-- §8.11 -->
        <li><strong>Its log is safe to share.</strong> It records launches, timings and errors, never what you typed or the paths of your files.</li>
        <!-- §3 State; §8.17 -->
        <li><strong>Its state is three folders you can read.</strong> Settings in <code>~/.config/seek</code>, history and what you opened in <code>~/Library/Application Support/Seek</code>, the saved index in <code>~/Library/Caches/Seek</code>. Your past searches are kept in one file there, and the menu clears it.</li>
      </ul>
      <p><a :href="withBase('/docs/understand/privacy')">What Seek stores, file by file</a>.</p>
    </section>

    <section aria-labelledby="get" class="get">
      <h2 id="get">Get it</h2>
      <!-- README Install; §1 Platform; .github/workflows/ci.yml Xcode version -->
      <p class="lead">Seek is built from source for now. It needs macOS 14 or later on Apple silicon, and Xcode 26.3 (Swift 6.2), the version its tests run on.</p>
      <pre><code>scripts/install.sh</code></pre>
      <p>That builds a release, signs <code>Seek.app</code>, copies it to <code>~/Applications</code> and stops: it does not start Seek, add a login item or change a shortcut. A signed, notarised download is on the list for later, not scheduled.</p>
      <p><a :href="withBase('/docs/start/install')">Build and install, step by step</a>.</p>
    </section>
  </main>

  <footer class="foot">
    <span>Seek, a keyboard launcher for macOS.</span>
    <span>Every name in the demo is invented.</span>
  </footer>
</template>

<style scoped>
.demo-note { text-align: center; margin: 1rem auto 0.4rem; }
.examples { display: flex; flex-wrap: wrap; justify-content: center; gap: 0.5rem; max-width: 52rem; margin: 0 auto; }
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
.examples button:hover { border-color: var(--ink-2); }
.examples code { background: none; padding: 0; color: var(--ink); }
.exhibits h3 { font-size: 1rem; margin: 0 0 0.2rem; }
.exhibits p { margin: 0 0 0.8rem; color: var(--ink-2); font-size: 0.93rem; }
section ul { padding-left: 1.2rem; }
section li { margin: 0.5rem 0; }
</style>
