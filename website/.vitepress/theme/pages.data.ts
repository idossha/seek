/**
 * The sidebar guard, run at every build. A page no sidebar entry links to builds cleanly and ships
 * reachable from nothing (VitePress's dead-link check only catches the opposite mistake), so the
 * build fails here for a page with no entry and for an entry with no page, naming each. It also
 * fails for a manual page without a `title` in its front matter, which the layout prints.
 */
import { createContentLoader } from 'vitepress'
import config from '../config'

declare const data: number
export { data }

const route = (url: string) => url.replace(/(?:index)?\.html$/, '').replace(/\/$/, '')

export default createContentLoader('docs/**/*.md', {
  transform(raw): number {
    const linked = new Set(config.themeConfig!.sidebar.flatMap((g) => g.items.map((i) => i.link)))
    const present = new Set(raw.map((p) => route(p.url)))
    const problems = [
      ...[...present].filter((u) => !linked.has(u)).map((u) => `  page with no sidebar entry: ${u}`),
      ...[...linked].filter((u) => !present.has(u)).map((u) => `  sidebar entry with no page: ${u}`),
      ...raw.filter((p) => !p.frontmatter.title).map((p) => `  page without a title: ${route(p.url)}`),
    ]
    if (problems.length > 0) throw new Error(['The sidebar in website/.vitepress/config.ts and the pages disagree.', ...problems].join('\n'))
    return raw.length
  },
})
