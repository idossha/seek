import { existsSync, openSync, readSync, closeSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { defineConfigWithTheme } from 'vitepress'

/**
 * The Seek website — VitePress config (website/.vitepress/config.ts).
 *
 * Written by hand: the title, head tags, URL layout and the sidebar. No prose lives here.
 * `base` comes from the environment so one build serves localhost (`/`) and a project path on
 * GitHub Pages (`/<repo>/`); the Pages workflow sets SITE_BASE. Leave it unset locally.
 * Nothing in `head` points off the site: no fonts, scripts or analytics from another host
 * (tests/browser/site.spec.ts asserts zero requests leave localhost).
 */
const base = process.env.SITE_BASE ?? '/'
const SITE = join(dirname(fileURLToPath(import.meta.url)), '..')

export interface SidebarItem {
  text: string
  link: string
}
export interface SidebarGroup {
  text: string
  items: SidebarItem[]
}
export interface SiteTheme {
  sidebar: SidebarGroup[]
}

/** Width and height of a PNG in pixels from its IHDR chunk; renders are 2x, so the page declares half. */
function pngSize(file: string): { w: number; h: number } | null {
  if (!existsSync(file)) return null
  const fd = openSync(file, 'r')
  const header = Buffer.alloc(24)
  readSync(fd, header, 0, 24, 0)
  closeSync(fd)
  return header.toString('latin1', 1, 4) === 'PNG' ? { w: header.readUInt32BE(16), h: header.readUInt32BE(20) } : null
}

const escapeAttr = (s: string) => s.replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/</g, '&lt;')

export default defineConfigWithTheme<SiteTheme>({
  title: 'Seek',
  description: 'A keyboard launcher for macOS that finds applications, files and folders as you type, and nothing else.',
  base,
  lang: 'en-GB',
  cleanUrls: true,
  // Written out: the build fails on a dead internal link, so the build is the link checker.
  ignoreDeadLinks: false,
  // Light and dark follow the system through prefers-color-scheme; no toggle, no script in <head>.
  appearance: false,
  srcExclude: ['README.md', 'tests/**', 'node_modules/**'],
  head: [
    ['link', { rel: 'icon', type: 'image/svg+xml', href: `${base}mark.svg` }],
    ['meta', { name: 'color-scheme', content: 'light dark' }],
    ['meta', { name: 'theme-color', content: '#ffffff', media: '(prefers-color-scheme: light)' }],
    ['meta', { name: 'theme-color', content: '#1e1e20', media: '(prefers-color-scheme: dark)' }],
  ],
  markdown: {
    theme: { light: 'github-light', dark: 'github-dark' },
    config(md) {
      // A wide table scrolls inside its own box instead of widening the page on a phone.
      md.renderer.rules.table_open = () => '<div class="table-wrap"><table>\n'
      md.renderer.rules.table_close = () => '</table></div>\n'
      // A paragraph that is only an image becomes a captioned figure (the alt text is the caption),
      // so no screenshot ships without words. `/shots/<name>.png` gets its dark twin
      // `<name>.dark.png` and the reader's theme picks one; width and height are half the 2x render,
      // so the page does not jump when it loads.
      md.core.ruler.push('figure', (state) => {
        const tokens = state.tokens
        for (let i = 0; i + 2 < tokens.length; i += 1) {
          const inline = tokens[i + 1]
          if (tokens[i].type !== 'paragraph_open' || inline.type !== 'inline') continue
          const children = (inline.children ?? []).filter((t) => !(t.type === 'text' && t.content.trim() === ''))
          if (children.length !== 1 || children[0].type !== 'image') continue
          const image = children[0]
          const src = image.attrGet('src') ?? ''
          const alt = image.children?.map((t) => t.content).join('') ?? image.content
          const shot = /^\/shots\/([\w.-]+)\.png$/.exec(src)
          if (!shot) throw new Error(`figure: only /shots/<name>.png renders are allowed, got ${src}`)
          const light = join(SITE, 'public', 'shots', `${shot[1]}.png`)
          const dark = join(SITE, 'public', 'shots', `${shot[1]}.dark.png`)
          const size = pngSize(light)
          if (!size || !existsSync(dark)) throw new Error(`figure: ${src} or its .dark twin is missing (run scripts/shots.sh)`)
          const attrs = ` width="${Math.round(size.w / 2)}" height="${Math.round(size.h / 2)}" alt="${escapeAttr(alt)}" loading="lazy"`
          // `/shots/…` is resolved by Vite from public/ and given the base, like any public asset
          const figure = new state.Token('html_block', '', 0)
          figure.content =
            `<figure class="shot"><img class="only-light" src="/shots/${shot[1]}.png"${attrs}>` +
            `<img class="only-dark" src="/shots/${shot[1]}.dark.png"${attrs}>` +
            `<figcaption>${md.utils.escapeHtml(alt)}</figcaption></figure>\n`
          tokens.splice(i, 3, figure)
        }
      })
    },
  },
  themeConfig: {
    // Hand-maintained, and guarded: theme/pages.data.ts fails the build for a page no entry links
    // to, and for an entry with no page. Adding a page means adding its line here, in one commit.
    sidebar: [
      {
        text: 'Start',
        items: [
          { text: 'Build and install', link: '/docs/start/install' },
          { text: 'First run and permissions', link: '/docs/start/first-run' },
          { text: 'Make it your ⌘Space', link: '/docs/start/command-space' },
        ],
      },
      {
        text: 'Search',
        items: [
          { text: 'Type less', link: '/docs/search/type-less' },
          { text: 'Fix a typo without retyping', link: '/docs/search/typos' },
          { text: 'Search inside a folder', link: '/docs/search/folder' },
          { text: 'Reopen a past search', link: '/docs/search/history' },
        ],
      },
      {
        text: 'Act',
        items: [
          { text: 'Open, reveal, copy', link: '/docs/act/open' },
          { text: 'The action menu', link: '/docs/act/menu' },
          { text: 'Open a folder in your terminal or editor', link: '/docs/act/terminal' },
          { text: 'Drag a result out', link: '/docs/act/drag' },
          { text: 'Move to Trash', link: '/docs/act/trash' },
          { text: 'Preview a file', link: '/docs/act/preview' },
        ],
      },
      {
        text: 'Tune',
        items: [
          { text: 'The config file', link: '/docs/tune/config' },
          { text: 'Leave folders out', link: '/docs/tune/exclude' },
          { text: 'Change the hotkey', link: '/docs/tune/hotkey' },
          { text: 'Change the font', link: '/docs/tune/font' },
          { text: 'Bring your history from another launcher', link: '/docs/tune/import' },
        ],
      },
      {
        text: 'Understand',
        items: [
          { text: 'How ranking works', link: '/docs/understand/ranking' },
          { text: 'What gets indexed', link: '/docs/understand/indexed' },
          { text: 'Privacy', link: '/docs/understand/privacy' },
          { text: 'Speed and how it is measured', link: '/docs/understand/speed' },
        ],
      },
      {
        text: 'Fix',
        items: [
          { text: 'It does not find a file', link: '/docs/fix/not-found' },
          { text: 'The hotkey does nothing', link: '/docs/fix/hotkey' },
          { text: 'seek-cli doctor', link: '/docs/fix/doctor' },
        ],
      },
    ],
  },
})
