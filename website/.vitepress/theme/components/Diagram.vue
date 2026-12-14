<script setup lang="ts">
/**
 * How it fits together, as one inline SVG themed by the site's tokens (light and dark follow the
 * page). Every box names a part of docs/ARCHITECTURE.md by its section: the walk (§6.2) builds the
 * index in memory and its snapshot on disk (§6.3, §6.5), FSEvents keeps it current (§6.6), the app
 * catalog adds applications (§7.1), the matcher ranks (§5) with the frecency file's bonus (§5.6,
 * §7.2), and the panel (§8) records each open back into frecency.
 */
const boxes = [
  { id: 'walk', x: 0, y: 40, w: 150, title: 'Walk', sub: 'names and dates, never contents', sec: '§6.2' },
  { id: 'index', x: 205, y: 40, w: 170, title: 'Index', sub: 'flat in memory, snapshot on disk', sec: '§6.3 §6.5' },
  { id: 'match', x: 430, y: 40, w: 150, title: 'Matcher', sub: 'tokens, typos, ranking', sec: '§5' },
  { id: 'panel', x: 635, y: 40, w: 125, title: 'Panel', sub: 'what you type and open', sec: '§8' },
  { id: 'fs', x: 205, y: 190, w: 170, title: 'FSEvents watcher', sub: 'changes, also across restarts', sec: '§6.6' },
  { id: 'apps', x: 430, y: 190, w: 150, title: 'App catalog', sub: 'the application folders', sec: '§7.1' },
  { id: 'fre', x: 635, y: 190, w: 125, title: 'Frecency', sub: 'what you opened, and for which query', sec: '§7.2' },
]
const H = 74
</script>

<template>
  <figure class="diagram">
    <svg viewBox="-4 18 768 270" role="img" aria-labelledby="diagram-title diagram-desc">
      <title id="diagram-title">How Seek fits together</title>
      <desc id="diagram-desc">
        A walk of your folders builds the index, kept in memory and saved as a snapshot. A file system watcher keeps the index current.
        The matcher searches the index and the app catalog, adds a bonus from the frecency file, and answers the panel.
        Every item you open from the panel is recorded in the frecency file.
      </desc>
      <defs>
        <marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M0 0 10 5 0 10z" class="head" />
        </marker>
      </defs>
      <!-- the main line: walk → index → matcher → panel -->
      <path d="M150 77H203" class="flow" marker-end="url(#arrow)" />
      <path d="M375 77H428" class="flow" marker-end="url(#arrow)" />
      <path d="M580 77H633" class="flow" marker-end="url(#arrow)" />
      <!-- feeders -->
      <path d="M290 190V116" class="flow" marker-end="url(#arrow)" />
      <path d="M505 190V116" class="flow" marker-end="url(#arrow)" />
      <path d="M672 190V150Q672 140 662 140H590Q580 140 576 130L560 116" class="flow" marker-end="url(#arrow)" />
      <!-- the loop back: each open is recorded -->
      <path d="M722 114V188" class="flow back" marker-end="url(#arrow)" />
      <text x="728" y="160" class="edge">open</text>
      <text x="294" y="160" class="edge">updates</text>
      <text x="584" y="160" class="edge" text-anchor="end">bonus</text>
      <g v-for="b in boxes" :key="b.id">
        <rect :x="b.x" :y="b.y" :width="b.w" :height="H" rx="10" :class="['box', b.id === 'match' && 'key']" />
        <text :x="b.x + 12" :y="b.y + 24" class="title">{{ b.title }}</text>
        <text :x="b.x + b.w" :y="b.y - 7" class="sec" text-anchor="end">{{ b.sec }}</text>
        <foreignObject :x="b.x + 12" :y="b.y + 32" :width="b.w - 22" :height="H - 36">
          <div xmlns="http://www.w3.org/1999/xhtml" class="sub">{{ b.sub }}</div>
        </foreignObject>
      </g>
    </svg>
  </figure>
</template>

<style scoped>
.diagram { margin: 2rem 0 0; max-width: 760px; }
svg { width: 100%; height: auto; display: block; overflow: visible; }
.box { fill: var(--bg); stroke: var(--rule); stroke-width: 1.2; }
.box.key { stroke: var(--accent); stroke-width: 1.6; }
.title { font: 600 14px var(--sans); fill: var(--ink); }
.sec { font: 11px var(--mono); fill: var(--ink-2); }
.sub { font: 12px/1.3 var(--sans); color: var(--ink-2); }
.flow { fill: none; stroke: var(--ink-2); stroke-width: 1.3; }
.flow.back { stroke: var(--accent); stroke-dasharray: 4 3; }
.head { fill: var(--ink-2); }
.edge { font: 11px var(--sans); fill: var(--ink-2); }
</style>
