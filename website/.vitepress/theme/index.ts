/**
 * The site's theme: a custom one, not VitePress's default (no top bar, no outline rail). A landing
 * page with a working panel, and a quiet manual with one left sidebar. VitePress supplies Markdown,
 * routing and highlighting; the layout and every component are here.
 */
import type { Theme } from 'vitepress'
import './style.css'
import Layout from './Layout.vue'
import KeyTable from './components/KeyTable.vue'
import ConfigTable from './components/ConfigTable.vue'
import MenuTable from './components/MenuTable.vue'
import SpeedTable from './components/SpeedTable.vue'

export default {
  Layout,
  enhanceApp({ app }) {
    // the components a manual page may place by name; each reads data/product.json
    app.component('KeyTable', KeyTable)
    app.component('ConfigTable', ConfigTable)
    app.component('MenuTable', MenuTable)
    app.component('SpeedTable', SpeedTable)
  },
} satisfies Theme
