<script setup lang="ts">
/**
 * A working replica of Seek's panel (docs/ARCHITECTURE.md §8) over the sample index, driven by the
 * same keys (data/product.json, read from KeyMap): ↑/↓ and ⌃N/⌃P/⌃J/⌃K move the sliding highlight
 * (§8.13), Tab scopes into a folder and ⇧Tab or ⌫ in an empty box leaves it (§8.15), ⌘K opens the
 * action menu (§8.18), ⌘Y the preview pane (§8.14), ⌘⌫ Move to Trash's confirmation (§8.22), ↑ in
 * an empty box recalls past searches (§8.17), and an empty box lists what you opened (§8.16).
 * Opening records the activation, so the matcher learns as the engine does (§5.6). A file's preview
 * shows a thumbnail once the selection rests 0.15 s (§8.14; drawn from the name by ThumbArt, where
 * the app asks Quick Look), and a row or the preview drags out as a file (§8.19): a drop on the
 * desk below records the activation and hides, a cancel leaves the panel as it was. Nothing is
 * opened, copied or moved: the footer says what the app would have done.
 */
import { computed, nextTick, ref, shallowRef, watch, onMounted } from 'vue'
import { Index, record, type Frecency, type Hit } from '../matcher.ts'
import product from '../../../data/product.json'
import { CLOCK, HOME, artOf, kindLabel, middle, nameOf, parentOf, rowDate, segments, tilde, typeOf } from '../panel-util.ts'
import KindIcon from './KindIcon.vue'
import ThumbArt from './ThumbArt.vue'

const props = defineProps<{ index: Index | null; count: number }>()

const ROW = 40
const VISIBLE = 9
const MOVE_MS = 120
/** §8.14: the selection rests this long before a thumbnail is asked for. */
const REST_MS = 150

const input = ref<HTMLInputElement | null>(null)
const list = ref<HTMLElement | null>(null)
const desk = ref<HTMLElement | null>(null)
const query = ref('')
const scopes = ref<string[]>([])
const hits = shallowRef<Hit[]>([])
const selected = ref(0)
const previewOn = ref(true)
const fits = ref(true)
const status = ref('')
const fre: Frecency = new Map()
const trashed = new Set<string>()
const history = ref<string[]>([])
const recall = ref<{ cursor: number; draft: string } | null>(null)
const snap = ref(false)
let lastMove = 0
const thumbFor = ref<string | null>(null)
let restTimer: ReturnType<typeof setTimeout> | undefined
const dropped = ref<Hit[]>([])
const dragging = ref<Hit | null>(null)
const over = ref(false)

interface MenuItem { title: string; disabled?: boolean }
interface Level { title?: string; items: MenuItem[] }
const menu = ref<{ levels: Level[]; filter: string; sel: number; hit: Hit } | null>(null)

const scope = computed(() => scopes.value[scopes.value.length - 1])
const current = computed(() => hits.value[selected.value])
const showPane = computed(() => previewOn.value && fits.value)
const thumbShown = computed(() => !!current.value && thumbFor.value === current.value.item.path && !!artOf(current.value.item))
// §8.14: holding ↓ asks for nothing; the thumbnail comes once the selection has rested
watch(current, (h) => {
  clearTimeout(restTimer)
  thumbFor.value = null
  if (h && artOf(h.item)) restTimer = setTimeout(() => (thumbFor.value = h.item.path), REST_MS)
})
const recentLabel = computed(() => !query.value.trim() && !scope.value && hits.value.length > 0)
const placeholder = computed(() => (scope.value ? `Search in ${nameOf(scope.value)}` : 'Search apps, folders and files'))

function run() {
  if (!props.index) return
  const answer = props.index.search(query.value, { scope: scope.value, frecency: fre, now: CLOCK, limit: 60 })
  hits.value = answer.hits.filter((h) => !trashed.has(h.item.path)).slice(0, 50)
  selected.value = 0 // §8.4: the first row is selected after every result update
  scrollTo(0, true)
}
/** The sample has no history of its own; a few opens make the empty box show Recent as the app does (§8.16). */
function seedRecents() {
  // `?nohistory` starts clean, so tests/browser can compare the demo with the engine's cold answers
  if (!props.index || fre.size > 0 || new URLSearchParams(location.search).has('nohistory')) return
  for (const [q, times] of [['safari', 3], ['reference library', 2], ['tavrin 2018', 1]] as const) {
    const top = props.index.search(q, { limit: 1, now: CLOCK }).hits[0]
    for (let i = 0; i < times && top; i += 1) record(fre, top.item.path, q, CLOCK)
  }
  history.value = ['tavrin 2018', 'reference library', 'safari']
}
watch(
  () => props.index,
  () => {
    seedRecents()
    run()
  },
)
onMounted(() => {
  seedRecents()
  run()
  // §8.14: the wide panel falls back to the narrow one without the pane when it does not fit;
  // the page column is narrower than the app's 1,060 pt, so here the list gives up the width
  const measure = () => (fits.value = (desk.value?.clientWidth ?? 0) >= 900)
  measure()
  new ResizeObserver(measure).observe(desk.value as HTMLElement)
})

function setQuery(text: string) {
  query.value = text
  recall.value = null
  run()
}

function onInput() {
  recall.value = null // typing leaves history mode, keeping the text (§8.17)
  status.value = ''
  run()
}

/** §8.13: the index changes at once; a move within 0.12 s of the last one snaps instead of sliding. */
function move(delta: number) {
  if (hits.value.length === 0) return
  const now = performance.now()
  snap.value = now - lastMove < MOVE_MS
  lastMove = now
  selected.value = Math.max(0, Math.min(hits.value.length - 1, selected.value + delta))
  scrollTo(selected.value, snap.value)
}

function scrollTo(i: number, instant: boolean) {
  nextTick(() => {
    const el = list.value
    if (!el) return
    const top = i * ROW
    const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches
    const behavior = instant || reduce ? 'instant' : 'smooth'
    if (top < el.scrollTop) el.scrollTo({ top, behavior })
    else if (top + ROW > el.scrollTop + el.clientHeight) el.scrollTo({ top: top + ROW - el.clientHeight, behavior })
  })
}

function remember() {
  const text = query.value.trim()
  if (!text) return
  history.value = [text, ...history.value.filter((h) => h !== text)].slice(0, 200)
}

/** ↩ and every menu action but Search in Folder: record the activation first (§8.6), then act. */
function activate(hit: Hit, verb: string, stays = false) {
  record(fre, hit.item.path, query.value, CLOCK)
  remember()
  status.value = `${verb} “${hit.title}” — in this demo nothing ${stays ? 'is copied' : 'opens'}.`
  if (!stays) hide(false)
}

function hide(clearStatus = true) {
  query.value = ''
  scopes.value = []
  recall.value = null
  menu.value = null
  if (clearStatus) status.value = 'Esc hides the panel; here it clears it.'
  run()
}

function scopeIn() {
  const h = current.value
  if (!h || h.item.kind === 'app') return
  const dir = h.item.kind === 'directory' ? h.item.path : h.item.path.slice(0, h.item.path.lastIndexOf('/'))
  if (dir === scope.value) return
  scopes.value = [...scopes.value, dir]
  query.value = ''
  recall.value = null
  run()
}

function scopeOut() {
  if (scopes.value.length === 0) return
  scopes.value = scopes.value.slice(0, -1)
  query.value = ''
  run()
}

// §8.17: ↑ in an empty box at the first row enters history; ↑ older, ↓ newer, ↓ past the newest restores the draft.
function historyUp(): boolean {
  if (recall.value) {
    recall.value.cursor = Math.min(history.value.length - 1, recall.value.cursor + 1)
  } else {
    if (history.value.length === 0) return false
    recall.value = { cursor: 0, draft: query.value }
  }
  query.value = history.value[recall.value.cursor]
  run()
  return true
}
function historyDown() {
  if (!recall.value) return
  if (recall.value.cursor === 0) {
    query.value = recall.value.draft
    recall.value = null
  } else {
    recall.value.cursor -= 1
    query.value = history.value[recall.value.cursor]
  }
  run()
}

/** §8.22 TrashPolicy, as far as the sample can tell. */
function trashRefusal(h: Hit): string | null {
  if (h.item.kind === 'app') return 'Apps are not moved to the Trash.'
  if (h.item.path === HOME) return 'Your home folder is not moved to the Trash.'
  if (h.item.path === scope.value) return 'The folder you are listing is not moved to the Trash.'
  return null
}

function trashLevel(h: Hit): Level {
  const n = nameOf(h.item.path)
  return {
    title: h.item.kind === 'directory' ? `Move the folder “${n}” to the Trash?` : `Move “${n}” to the Trash?`,
    items: [{ title: 'Move to Trash' }, { title: 'Cancel' }],
  }
}

function openMenu() {
  const h = current.value
  if (!h) return
  const kind = h.item.kind === 'directory' ? 'directory' : h.item.kind
  // the sample's apps carry no bundle identifier, so Copy Bundle Identifier is not offered (§8.18)
  const items = (product.menus[kind] as string[]).filter((t) => t !== 'Copy Bundle Identifier').map((title) => ({ title }))
  if (!trashRefusal(h)) items.push({ title: product.menus.trash })
  menu.value = { levels: [{ items }], filter: '', sel: 0, hit: h }
}

const menuItems = computed(() => {
  const m = menu.value
  if (!m) return []
  const level = m.levels[m.levels.length - 1]
  const f = m.filter.toLowerCase()
  return level.items.filter((i) => i.title.toLowerCase().includes(f))
})
const menuHeader = computed(() => {
  const m = menu.value
  if (!m) return ''
  if (m.filter) return m.filter
  const level = m.levels[m.levels.length - 1]
  return level.title ?? (m.levels.length > 1 ? 'Open With — type to filter' : 'Type to filter actions')
})

function runMenu() {
  const m = menu.value
  const item = menuItems.value[m?.sel ?? 0]
  if (!m || !item || item.disabled) return
  const h = m.hit
  const t = item.title
  if (t === 'Open With ▸') {
    m.levels.push({ items: [{ title: 'The apps macOS offers for this file', disabled: true }] })
    m.filter = ''
    m.sel = 0
    return
  }
  if (t === product.menus.trash && m.levels.length === 1) {
    m.levels.push(trashLevel(h))
    m.filter = ''
    m.sel = 0
    return
  }
  if (t === 'Cancel') return menuBack()
  menu.value = null
  if (t === product.menus.trash) return trash(h)
  if (t === 'Search in Folder' || t === 'Search Inside') return scopeIn()
  if (t.startsWith('Copy')) {
    const what = t === 'Copy Path' ? h.item.path : t === 'Copy Path with ~' ? tilde(h.item.path) : t === 'Copy Name' ? nameOf(h.item.path) : ''
    record(fre, h.item.path, query.value, CLOCK)
    remember()
    status.value = `Copied ${what} — in this demo nothing is copied.`
    return
  }
  activate(h, t === 'Reveal in Finder' ? 'Revealed' : t.includes('Terminal') ? 'Opened a terminal at' : t === 'Open in Editor' ? 'Opened in your editor' : 'Opened')
}

function menuBack() {
  const m = menu.value
  if (!m) return
  if (m.levels.length > 1) {
    m.levels.pop()
    m.filter = ''
    m.sel = 0
  } else menu.value = null
}

function trash(h: Hit) {
  trashed.add(h.item.path)
  const at = selected.value
  hits.value = hits.value.filter((x) => x.item.path !== h.item.path)
  selected.value = Math.min(at, Math.max(0, hits.value.length - 1)) // the next row takes its place
  status.value = `Moved “${h.title}” to the Trash — in this demo nothing is moved.`
}

/**
 * §8.19: the drag carries the file (its path as a file URL); the drag image is the row's icon and
 * name. The page cannot hand the browser a real file, so a drop counts only on the desk below.
 */
function dragStart(e: DragEvent, h: Hit, from: HTMLElement | null) {
  if (!e.dataTransfer) return
  dragging.value = h
  e.dataTransfer.effectAllowed = 'copy'
  e.dataTransfer.setData('text/uri-list', `file://${encodeURI(h.item.path)}`)
  e.dataTransfer.setData('text/plain', h.item.path)
  const icon = from?.querySelector('.kind-icon, .thumb')
  if (icon) {
    const ghost = document.createElement('div')
    ghost.className = 'seek-drag-ghost'
    ghost.append(icon.cloneNode(true), Object.assign(document.createElement('span'), { textContent: h.title }))
    document.body.append(ghost)
    e.dataTransfer.setDragImage(ghost, 14, 14)
    setTimeout(() => ghost.remove(), 0)
  }
}
/** The drag's end decides (§8.19): a cancel leaves the panel shown, with the field focused again. */
function dragEnd() {
  dragging.value = null
  over.value = false
  input.value?.focus()
}
function onDrop(e: DragEvent) {
  e.preventDefault()
  const h = dragging.value
  over.value = false
  if (!h) return
  dropped.value = [h, ...dropped.value.filter((x) => x.item.path !== h.item.path)].slice(0, 6)
  // a drop records the activation as ↩ does (frecency and history, §8.6) and hides
  record(fre, h.item.path, query.value, CLOCK)
  remember()
  status.value = `Dropped “${h.title}” on the desk — in this demo nothing is copied.`
  hide(false)
}
function onDragOver(e: DragEvent) {
  if (!dragging.value) return
  e.preventDefault()
  if (e.dataTransfer) e.dataTransfer.dropEffect = 'copy'
  over.value = true
}

function onKey(e: KeyboardEvent) {
  const cmd = e.metaKey
  const ctrl = e.ctrlKey && !e.metaKey && !e.altKey
  const plain = !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey
  const k = e.key.length === 1 ? e.key.toLowerCase() : e.key
  const m = menu.value
  let handled = true
  if (m) {
    if (cmd && k === 'k') menu.value = null
    else if ((plain && k === 'ArrowDown') || (ctrl && (k === 'n' || k === 'j'))) m.sel = Math.min(menuItems.value.length - 1, m.sel + 1)
    else if ((plain && k === 'ArrowUp') || (ctrl && (k === 'p' || k === 'k'))) m.sel = Math.max(0, m.sel - 1)
    else if (plain && k === 'Enter') runMenu()
    else if (plain && k === 'Escape') menuBack()
    else if (plain && k === 'Backspace') { m.filter = m.filter.slice(0, -1); m.sel = 0 }
    else if (!e.metaKey && !e.ctrlKey && e.key.length === 1) { m.filter += e.key; m.sel = 0 }
    else if (k !== 'Tab') handled = true // other keys are swallowed while the menu is open
    else handled = false
  } else if (plain && k === 'ArrowDown') {
    if (recall.value) historyDown()
    else move(1)
  } else if (plain && k === 'ArrowUp') {
    if (recall.value || (query.value === '' && (selected.value === 0 || hits.value.length === 0))) {
      if (!historyUp()) move(-1)
    } else move(-1)
  } else if (ctrl && (k === 'n' || k === 'j')) {
    recall.value = null
    move(1)
  } else if (ctrl && (k === 'p' || k === 'k')) {
    recall.value = null
    move(-1)
  } else if (plain && k === 'Enter' && current.value) activate(current.value, 'Opened')
  else if (cmd && !e.shiftKey && k === 'Enter' && current.value) activate(current.value, 'Revealed')
  else if (plain && k === 'Escape') hide()
  else if (plain && k === 'Tab') scopeIn()
  else if (e.shiftKey && !cmd && !e.ctrlKey && k === 'Tab') scopeOut()
  else if (plain && k === 'Backspace' && query.value === '' && scopes.value.length > 0) scopeOut()
  else if (cmd && k === 'Backspace' && current.value) {
    const why = trashRefusal(current.value)
    if (why) status.value = why
    else menu.value = { levels: [{ items: [] }, trashLevel(current.value)], filter: '', sel: 0, hit: current.value }
  } else if (cmd && k === 'c' && current.value && !hasSelection()) {
    record(fre, current.value.item.path, query.value, CLOCK)
    remember()
    status.value = `Copied ${current.value.item.path} — in this demo nothing is copied.`
  } else if (cmd && k === 'y') togglePreview()
  else if (cmd && k === 'k') openMenu()
  else handled = false
  if (handled) e.preventDefault()
}

const hasSelection = () => !!input.value && input.value.selectionStart !== input.value.selectionEnd

function togglePreview() {
  previewOn.value = !previewOn.value
  input.value?.focus()
}
function toggleMenu() {
  if (menu.value) menu.value = null
  else openMenu()
  input.value?.focus()
}

function clickRow(i: number) {
  // the focus returns to the field on click or at the drag's end, so a press can still start a drag
  selected.value = i
}

const listing = computed(() => {
  const h = current.value
  if (!h || h.item.kind !== 'directory' || !props.index) return null
  const a = props.index.search('', { scope: h.item.path, limit: 12 })
  return { count: a.totalMatched, names: a.hits.map((x) => x.title) }
})
const fullDate = new Intl.DateTimeFormat('en-GB', { dateStyle: 'medium', timeStyle: 'short', timeZone: 'UTC' })

defineExpose({ setQuery, focus: () => input.value?.focus() })
</script>

<template>
  <div ref="desk" class="desk">
    <div
      class="panel"
      :class="{ wide: showPane, snap }"
      :style="{ '--rows': hits.length > 0 || showPane ? Math.min(VISIBLE, showPane ? VISIBLE : hits.length) : 0 }"
    >
      <div class="field-row">
        <svg class="glass" viewBox="0 0 20 20" aria-hidden="true"><circle cx="8.5" cy="8.5" r="5.5" /><path d="M12.6 12.6 17 17" /></svg>
        <span v-if="scope" class="chip" :title="tilde(scope)" data-testid="chip">{{ middle(nameOf(scope)) }}</span>
        <input
          ref="input"
          v-model="query"
          class="field"
          type="text"
          role="combobox"
          aria-label="Search the sample index"
          aria-controls="demo-list"
          :aria-expanded="hits.length > 0"
          :aria-activedescendant="current ? `demo-row-${selected}` : undefined"
          :placeholder="placeholder"
          autocomplete="off"
          autocapitalize="off"
          spellcheck="false"
          @input="onInput"
          @keydown="onKey"
        />
      </div>
      <div class="body">
        <div class="list-col">
          <div v-if="recentLabel" class="recent-label">Recent</div>
          <div id="demo-list" ref="list" class="list" role="listbox" aria-label="Results">
            <div
              v-if="current"
              class="highlight"
              data-testid="highlight"
              :style="{ transform: `translateY(${selected * ROW}px)` }"
            />
            <div
              v-for="(h, i) in hits"
              :id="`demo-row-${i}`"
              :key="h.item.path"
              class="row"
              role="option"
              :aria-selected="i === selected"
              :data-tier="h.tier"
              draggable="true"
              @mousedown="clickRow(i)"
              @click="input?.focus()"
              @dblclick="activate(h, 'Opened')"
              @dragstart="dragStart($event, h, $event.currentTarget as HTMLElement)"
              @dragend="dragEnd"
            >
              <span class="icon">
                <KindIcon :item="h.item" :title="h.title" />
                <i v-if="h.tier === 'typo'" class="mark dot" title="Spelling corrected" />
                <i v-else-if="h.tier === 'partial'" class="mark bar" title="Some words left out" />
              </span>
              <span class="texts">
                <span class="title"><template v-for="(s, k) in segments(h.title, h.titleMatches)" :key="k"><b v-if="s.m">{{ s.t }}</b><template v-else>{{ s.t }}</template></template></span>
                <span class="parent">{{ parentOf(h.item.path) }}</span>
              </span>
              <span class="meta"><span>{{ kindLabel(h.item.kind) }}</span><span class="date">{{ rowDate(h.item) }}</span></span>
            </div>
          </div>
          <div v-if="status" class="footer" role="status" data-testid="status">{{ status }}</div>
        </div>
        <aside v-if="showPane && current" class="pane" aria-label="Preview">
          <div
            class="pane-icon"
            draggable="true"
            title="Drag out as a file"
            data-testid="pane-image"
            @dragstart="dragStart($event, current, $event.currentTarget as HTMLElement)"
            @dragend="dragEnd"
          >
            <ThumbArt v-if="thumbShown" :key="current.item.path" :item="current.item" class="fade" />
            <KindIcon v-else :item="current.item" :title="current.title" :size="96" />
          </div>
          <div class="pane-name">{{ current.title }}</div>
          <dl>
            <dt>Kind</dt><dd>{{ typeOf(current.item) }}</dd>
            <template v-if="current.item.kind !== 'app'"><dt>Modified</dt><dd>{{ fullDate.format(new Date(current.item.mtime * 1000)) }}</dd></template>
            <dt>Where</dt><dd>{{ parentOf(current.item.path) }}</dd>
            <template v-if="listing"><dt>Items</dt><dd>{{ listing.count }}</dd></template>
          </dl>
          <ul v-if="listing" class="children"><li v-for="n in listing.names" :key="n">{{ n }}</li></ul>
        </aside>
        <div v-if="menu" class="menu" role="dialog" aria-label="Actions" data-testid="menu">
          <div class="menu-head" :class="{ prompt: !menu.filter && !menu.levels[menu.levels.length - 1].title }">{{ menuHeader }}</div>
          <ul role="listbox" aria-label="Actions">
            <li
              v-for="(item, i) in menuItems"
              :key="item.title"
              role="option"
              :aria-selected="i === menu.sel"
              :aria-disabled="item.disabled || undefined"
              :class="{ on: i === menu.sel, disabled: item.disabled }"
              @mousedown.prevent="menu.sel = i; runMenu(); input?.focus()"
            >{{ item.title }}</li>
            <li v-if="menuItems.length === 0" class="disabled">No action matches</li>
          </ul>
        </div>
      </div>
    </div>
    <div
      class="drop"
      :class="{ over, armed: !!dragging }"
      data-testid="drop"
      aria-label="Drop target: drag a row or the preview here"
      @dragover="onDragOver"
      @dragleave="over = false"
      @drop="onDrop"
    >
      <template v-if="dropped.length === 0">
        <span class="drop-hint">Drag a row or the preview here, as you would into Finder, Mail or a terminal</span>
      </template>
      <div v-for="d in dropped" v-else :key="d.item.path" class="dropped" :title="tilde(d.item.path)">
        <ThumbArt v-if="artOf(d.item)" :item="d.item" class="mini" />
        <KindIcon v-else :item="d.item" :title="d.title" :size="40" />
        <span>{{ d.title }}</span>
      </div>
    </div>
    <!-- while a drag is on, a drop target stays in view at the window's foot, wherever the page is scrolled -->
    <div
      v-if="dragging"
      class="dock"
      :class="{ over }"
      data-testid="dock"
      @dragover="onDragOver"
      @dragleave="over = false"
      @drop="onDrop"
    >Drop “{{ dragging.title }}” here</div>
    <div class="controls">
      <button type="button" :aria-pressed="!!menu" @click="toggleMenu"><kbd>⌘K</kbd> Actions</button>
      <button type="button" :aria-pressed="showPane" :disabled="!fits" @click="togglePreview"><kbd>⌘Y</kbd> Preview</button>
      <span class="hint"><kbd>Tab</kbd> into a folder, <kbd>⇧Tab</kbd> back · <kbd>↑</kbd> in an empty box recalls a search</span>
    </div>
  </div>
</template>

<style scoped>
.desk {
  background: var(--desk);
  border-radius: 18px;
  padding: clamp(1rem, 4vw, 3.5rem) clamp(0.5rem, 3vw, 2.5rem) 1.4rem;
  display: flex;
  flex-direction: column;
  align-items: center;
}
.panel {
  --w: 760px;
  width: min(var(--w), 100%);
  background: var(--surface);
  backdrop-filter: blur(24px) saturate(1.4);
  -webkit-backdrop-filter: blur(24px) saturate(1.4);
  border-radius: 12px;
  box-shadow: var(--shadow);
  overflow: hidden;
  font-family: var(--sans);
  color: var(--ink);
  text-align: left;
  transition: width 0.1s ease-out;
}
.panel.wide { --w: 1060px; }
.field-row { height: 54px; display: flex; align-items: center; gap: 10px; padding: 0 18px; border-bottom: 1px solid var(--rule); }
.glass { width: 20px; height: 20px; flex: none; fill: none; stroke: var(--ink-2); stroke-width: 2; stroke-linecap: round; }
.field { flex: 1; min-width: 0; border: 0; background: none; outline: none; font: 22px/1.2 var(--sans); color: var(--ink); padding: 0; }
.field::placeholder { color: var(--ink-2); opacity: 0.8; }
.field:focus-visible { outline: none; }
.panel:has(.field:focus-visible) { box-shadow: var(--shadow), 0 0 0 3px color-mix(in srgb, var(--accent) 45%, transparent); }
.chip {
  flex: none;
  max-width: 220px;
  padding: 3px 9px;
  border-radius: 7px;
  background: color-mix(in srgb, var(--accent) 16%, transparent);
  color: var(--ink);
  font-size: 13.5px;
  white-space: nowrap;
}
.body { position: relative; display: flex; }
.list-col { flex: 1; min-width: 0; }
.recent-label { font-size: 11px; font-weight: 700; color: var(--ink-2); padding: 8px 18px 0; height: 22px; }
.list {
  position: relative;
  height: calc(var(--rows) * 40px);
  max-height: calc(9 * 40px);
  overflow-y: auto;
  margin: 6px 0;
  overscroll-behavior: contain;
}
.list:empty, .panel[style*='--rows: 0'] .list { margin: 0; }
.highlight {
  position: absolute;
  left: 6px;
  right: 6px;
  top: 0;
  height: 40px;
  border-radius: 7px;
  background: var(--selection);
  transition: transform 0.12s ease-out;
}
.panel.snap .highlight { transition: none; }
.row { position: relative; height: 40px; display: flex; align-items: center; gap: 10px; padding: 0 18px 0 16px; cursor: default; }
.row[aria-selected='true'] { color: var(--on-accent); }
.row[aria-selected='true'] .parent, .row[aria-selected='true'] .meta { color: color-mix(in srgb, var(--on-accent) 82%, transparent); }
.icon { position: relative; flex: none; }
.mark { position: absolute; right: -3px; top: -2px; background: #e08a00; border: 1.5px solid var(--surface); }
.mark.dot { width: 8px; height: 8px; border-radius: 50%; }
.mark.bar { width: 10px; height: 5px; border-radius: 2px; }
.row[aria-selected='true'] .mark { background: var(--on-accent); border-color: var(--selection); }
.texts { flex: 1; min-width: 0; display: flex; flex-direction: column; line-height: 1.2; }
.title { font-size: 13.5px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.title b { font-weight: 700; }
.parent { font-size: 11px; color: var(--ink-2); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.meta { flex: none; display: flex; flex-direction: column; align-items: flex-end; font-size: 11px; color: var(--ink-2); line-height: 1.25; font-variant-numeric: tabular-nums; }
.footer { border-top: 1px solid var(--rule); font-size: 12px; color: var(--ink-2); padding: 5px 18px; min-height: 26px; }
.pane { width: 280px; flex: none; border-left: 1px solid var(--rule); padding: 16px 18px; font-size: 12px; height: calc(9 * 40px + 12px); overflow: hidden; }
.pane-icon { display: flex; justify-content: center; align-items: center; padding: 6px 0 12px; min-height: 112px; cursor: grab; }
.pane-icon :deep(.thumb) { max-height: 160px; width: auto; }
.pane-icon :deep(.thumb.fade) { animation: fade-in 0.15s ease-out; }
@keyframes fade-in { from { opacity: 0; } }
.row[draggable='true'] { -webkit-user-drag: element; }
.drop {
  width: min(760px, 100%);
  min-height: 92px;
  margin-top: 1.1rem;
  border: 1.5px dashed color-mix(in srgb, var(--paper) 45%, transparent);
  border-radius: 12px;
  display: flex;
  align-items: center;
  justify-content: center;
  flex-wrap: wrap;
  gap: 0.6rem 1.4rem;
  padding: 0.7rem 1rem;
  color: var(--paper);
  transition: background-color 0.12s, border-color 0.12s;
}
.drop.armed { border-color: var(--paper); }
.drop.over { background: color-mix(in srgb, var(--paper) 14%, transparent); }
.dock {
  position: fixed;
  left: 50%;
  bottom: 24px;
  transform: translateX(-50%);
  z-index: 20;
  width: min(560px, 90vw);
  padding: 1.6rem 1rem;
  border-radius: 14px;
  background: var(--desk);
  border: 1.5px dashed var(--paper);
  box-shadow: var(--shadow);
  color: var(--paper);
  font-size: 0.95rem;
  text-align: center;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  animation: fade-in 0.12s ease-out;
}
.dock.over { outline: 3px solid color-mix(in srgb, var(--paper) 55%, transparent); outline-offset: 3px; }
.drop-hint { font-size: 0.85rem; text-align: center; }
.dropped { width: 84px; display: flex; flex-direction: column; align-items: center; gap: 4px; font-size: 11px; text-align: center; }
.dropped span { max-width: 84px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.dropped :deep(.thumb.mini) { width: auto; height: 40px; }
.pane-name { font-size: 13.5px; font-weight: 600; word-break: break-word; margin-bottom: 8px; }
.pane dl { display: grid; grid-template-columns: auto 1fr; gap: 3px 10px; margin: 0; }
.pane dt { color: var(--ink-2); }
.pane dd { margin: 0; word-break: break-all; }
.children { list-style: none; padding: 8px 0 0; margin: 8px 0 0; border-top: 1px solid var(--rule); color: var(--ink-2); }
.children li { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; line-height: 1.55; }
.menu {
  position: absolute;
  top: 6px;
  right: 8px;
  width: 280px;
  background: var(--raised);
  border-radius: 10px;
  box-shadow: var(--shadow);
  font-size: 13.5px;
  overflow: hidden;
  z-index: 2;
}
.menu-head { padding: 9px 12px 7px; border-bottom: 1px solid var(--rule); white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.menu-head.prompt { color: var(--ink-2); }
.menu ul { list-style: none; margin: 0; padding: 5px; }
.menu li { padding: 5px 8px; border-radius: 6px; }
.menu li.on { background: var(--selection); color: var(--on-accent); }
.menu li.disabled { color: var(--ink-2); }
.controls { display: flex; flex-wrap: wrap; align-items: center; justify-content: center; gap: 0.6rem 1rem; margin-top: 1.1rem; font-size: 0.85rem; color: var(--paper); }
.controls button {
  font: inherit;
  color: var(--ink);
  background: var(--raised);
  border: 1px solid var(--rule);
  border-radius: 8px;
  padding: 0.3rem 0.7rem;
  cursor: pointer;
}
.controls button[aria-pressed='true'] { border-color: var(--accent); }
.controls button:disabled { opacity: 0.5; cursor: default; }
.controls kbd { font-size: 0.8rem; border: 0; background: none; padding: 0; min-width: 0; }
@media (max-width: 760px) {
  .meta { display: none; }
  .hint { display: none; }
}
</style>
