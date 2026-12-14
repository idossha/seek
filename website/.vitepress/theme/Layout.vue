<script setup lang="ts">
import { computed } from 'vue'
import { Content, useData, useRoute, withBase } from 'vitepress'
import type { SiteTheme } from '../config'
import Home from './components/Home.vue'
import Mark from './components/Mark.vue'
// Importing the loader is what runs the sidebar guard at build time (pages.data.ts).
import { data as pageCount } from './pages.data'
void pageCount

const { frontmatter, page, theme } = useData<SiteTheme>()
const route = useRoute()

/** `/docs/a`, `/docs/a.html` and a base-prefixed form are one page. */
const norm = (p: string) => p.replace(/[?#].*$/, '').replace(/(?:index)?\.html$/, '').replace(/\/$/, '')
const flat = computed(() => theme.value.sidebar.flatMap((g) => g.items.map((i) => ({ ...i, group: g.text }))))
const here = computed(() => flat.value.findIndex((i) => norm(withBase(i.link)) === norm(route.path)))
const prev = computed(() => (here.value > 0 ? flat.value[here.value - 1] : null))
const next = computed(() => (here.value >= 0 && here.value < flat.value.length - 1 ? flat.value[here.value + 1] : null))
const section = computed(() => (here.value >= 0 ? flat.value[here.value].group : ''))
</script>

<template>
  <a class="skip" href="#content">Skip to content</a>
  <Home v-if="frontmatter.layout === 'home'" />
  <div v-else class="docs">
    <nav class="sidebar" aria-label="Manual">
      <a class="wordmark" :href="withBase('/')"><Mark />Seek</a>
      <template v-for="group in theme.sidebar" :key="group.text">
        <h2>{{ group.text }}</h2>
        <ul>
          <li v-for="item in group.items" :key="item.link">
            <a :href="withBase(item.link)" :aria-current="norm(withBase(item.link)) === norm(route.path) ? 'page' : undefined">{{ item.text }}</a>
          </li>
        </ul>
      </template>
    </nav>
    <main id="content" class="docs-main">
      <article class="article">
        <template v-if="page.isNotFound">
          <h1>Page not found</h1>
          <p>Nothing lives at this address. Start from <a :href="withBase('/docs/start/install')">Build and install</a> or the <a :href="withBase('/')">home page</a>.</p>
        </template>
        <template v-else>
          <h1>
            <span v-if="section" class="page-section">{{ section }} ›</span>
            {{ frontmatter.title }}
          </h1>
          <Content />
          <nav class="pager" aria-label="Previous and next page">
            <a v-if="prev" :href="withBase(prev.link)"><span>Previous</span>{{ prev.text }}</a><i v-else />
            <a v-if="next" :href="withBase(next.link)" style="text-align: right"><span>Next</span>{{ next.text }}</a>
          </nav>
        </template>
      </article>
    </main>
  </div>
</template>
