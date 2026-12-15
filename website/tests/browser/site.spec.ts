/**
 * Browser tests of the built site (playwright.config.ts: headless Chromium, the production build).
 *
 * What: the demo panel answers as the engine does (first row and emphasised offsets from
 * tests/fixtures/engine-top.json, written by `seek-cli query --sample`, not by the site), moves its
 * selection, scopes into a folder and leaves it, opens and filters the action menu; body text meets
 * WCAG AA contrast in light and dark, computed here from the page's own colours; a crawl of every
 * page makes no request off localhost and finds no dead internal link; the page is usable from the
 * keyboard with a visible focus; reduced motion stops the transitions; no page logs an error.
 * Where the expectations come from: the engine fixture, data/product.json (read from the Swift
 * sources), and WCAG 2.2's contrast formula. Reproduce: cd website && npm run build && npx playwright test.
 * 2026-12-14.
 */
import { test, expect, type Locator, type Page } from '@playwright/test'
import { readFileSync } from 'node:fs'

const read = (rel: string) => JSON.parse(readFileSync(new URL(rel, import.meta.url), 'utf8'))
const engine: { answers: { query: string; hits: { title: string; titleMatches: number[]; kind: string }[] }[] } = read(
  '../fixtures/engine-top.json',
)
const product = read('../../data/product.json')
const answer = (q: string) => engine.answers.find((a) => a.query === q)!.hits

const field = (page: Page) => page.getByRole('combobox', { name: 'Search the sample index' })
const rows = (page: Page) => page.locator('#demo-list [role=option]')
const selectedIndex = (page: Page) =>
  rows(page).evaluateAll((els) => els.findIndex((e) => e.getAttribute('aria-selected') === 'true'))

async function openDemo(page: Page, query?: string) {
  await page.goto('/?nohistory')
  // the sample index is loaded once the example buttons can drive it
  await expect(page.locator('.demo-note')).toContainText('3,070')
  if (query !== undefined) await search(page, query)
}
async function search(page: Page, query: string) {
  await field(page).fill(query)
  await expect(rows(page).first()).toBeVisible()
}
/**
 * An HTML5 drag with the real mouse: press, a few small moves to start the drag, then to the target.
 * The target is found after the drag starts, since the dock only exists during one.
 */
async function drag(page: Page, from: Locator, to: () => Locator) {
  const a = (await from.boundingBox())!
  await page.mouse.move(a.x + a.width / 2, a.y + a.height / 2)
  await page.mouse.down()
  await page.mouse.move(a.x + a.width / 2 + 6, a.y + a.height / 2 + 6, { steps: 4 })
  const target = to()
  await expect(target).toBeVisible()
  const b = (await target.boundingBox())!
  await page.mouse.move(b.x + b.width / 2, b.y + b.height / 2, { steps: 8 })
  await page.mouse.up()
}
/** The UTF-16 offsets of the bold characters of row `i`'s title, read back from the DOM. */
const boldOffsets = (page: Page, i: number) =>
  rows(page)
    .nth(i)
    .locator('.title')
    .evaluate((el) => {
      const out: number[] = []
      let at = 0
      for (const node of el.childNodes) {
        const text = node.textContent ?? ''
        if (node.nodeName === 'B') for (let k = 0; k < text.length; k += 1) out.push(at + k)
        at += text.length
      }
      return out
    })

test.describe('the demo panel', () => {
  test('typing a query puts the engine’s first answer first, every relevance query', async ({ page }) => {
    await openDemo(page)
    let agree = 0
    const misses: string[] = []
    const answered = engine.answers.filter((a) => a.hits.length > 0)
    for (const a of answered) {
      await field(page).fill(a.query)
      const first = rows(page).first().locator('.title')
      await expect(first).toBeVisible()
      if ((await first.textContent()) === a.hits[0].title) agree += 1
      else misses.push(a.query)
    }
    // a query the engine answers with nothing leaves the demo's list empty too
    for (const a of engine.answers.filter((x) => x.hits.length === 0)) {
      await field(page).fill(a.query)
      await expect(rows(page)).toHaveCount(0)
    }
    console.log(`demo in the browser: top-1 ${agree}/${answered.length} agree with seek-cli query --sample`)
    expect(misses).toEqual([])
  })

  test('matched characters are emphasised at the engine’s offsets', async ({ page }) => {
    await openDemo(page)
    for (const q of ['2018 tavrin', 'dorrfeld', 'vsc', 'tarvin']) {
      await search(page, q)
      const hits = answer(q)
      for (let i = 0; i < Math.min(3, hits.length); i += 1) {
        await expect(rows(page).nth(i).locator('.title')).toHaveText(hits[i].title)
        expect(await boldOffsets(page, i), `${q} row ${i}`).toEqual(hits[i].titleMatches)
      }
    }
  })

  test('↓ ↑ and ⌃N ⌃P ⌃J ⌃K move the selection and the highlight follows it', async ({ page }) => {
    await openDemo(page, 'tavrin')
    const highlightY = () =>
      page.getByTestId('highlight').evaluate((el) => new DOMMatrixReadOnly(getComputedStyle(el).transform).m42)
    expect(await selectedIndex(page)).toBe(0)
    const steps: [string, number][] = [['ArrowDown', 1], ['Control+n', 2], ['Control+j', 3], ['Control+p', 2], ['Control+k', 1], ['ArrowUp', 0]]
    for (const [key, want] of steps) {
      await field(page).press(key)
      expect(await selectedIndex(page), key).toBe(want)
      // the slide lasts 0.12 s; wait for it to end, then read the transform's y
      await expect.poll(highlightY, { timeout: 2000 }).toBe(want * 40)
    }
  })

  test('Tab scopes into a folder with a chip; ⇧Tab and ⌫ in an empty box leave it', async ({ page }) => {
    await openDemo(page, 'reference library')
    await expect(rows(page).first().locator('.title')).toHaveText('reference_library')
    await field(page).press('Tab')
    await expect(page.getByTestId('chip')).toHaveText('reference_library')
    await expect(field(page)).toHaveValue('')
    await expect(field(page)).toHaveAttribute('placeholder', 'Search in reference_library')
    // the list is the folder's own children
    const parents = await rows(page).locator('.parent').allTextContents()
    expect(parents.length).toBeGreaterThan(0)
    expect(new Set(parents)).toEqual(new Set(['~/Research/reference_library']))
    await field(page).press('Shift+Tab')
    await expect(page.getByTestId('chip')).toHaveCount(0)

    await search(page, 'reference library')
    await field(page).press('Tab')
    await expect(page.getByTestId('chip')).toBeVisible()
    await field(page).press('Backspace')
    await expect(page.getByTestId('chip')).toHaveCount(0)
  })

  test('⌘K opens the menu for the row’s kind; typing filters it; Esc closes it', async ({ page }) => {
    await openDemo(page, '2018 tavrin')
    await field(page).press('Meta+k')
    const items = page.getByTestId('menu').getByRole('option')
    await expect(items).toHaveText([...product.menus.file, product.menus.trash])
    await field(page).pressSequentially('cop')
    await expect(items).toHaveText(product.menus.file.filter((t: string) => t.toLowerCase().includes('cop')))
    await expect(page.getByTestId('menu')).toContainText('cop')
    await field(page).press('Escape')
    await expect(page.getByTestId('menu')).toHaveCount(0)
    // the visible button does the same, for a reader without the shortcut
    await page.getByRole('button', { name: '⌘K Actions' }).click()
    await expect(page.getByTestId('menu')).toBeVisible()
  })

  test('↩ records the open: the item is first under that search, and ↑ recalls the search', async ({ page }) => {
    await openDemo(page, 'brask 2025')
    const paper = answer('brask 2025').find((h) => h.title.startsWith('Brask_2025'))!
    expect(await rows(page).first().locator('.title').textContent()).not.toBe(paper.title)
    const at = (await rows(page).locator('.title').allTextContents()).indexOf(paper.title)
    for (let i = 0; i < at; i += 1) await field(page).press('ArrowDown')
    await field(page).press('Enter')
    await expect(page.getByTestId('status')).toContainText(paper.title)
    await search(page, 'brask 2025')
    await expect(rows(page).first().locator('.title')).toHaveText(paper.title)
    await search(page, 'tavrin')
    await field(page).press('ArrowUp')
    await expect(field(page), 'with text typed ↑ never recalls (§8.17)').toHaveValue('tavrin')
    await field(page).fill('')
    await field(page).press('ArrowUp')
    await expect(field(page)).toHaveValue('brask 2025')
  })

  test('a file’s thumbnail waits for the selection to rest 0.15 s, then shows the file’s kind (§8.14)', async ({ page }) => {
    await openDemo(page, 'screenshot 2024')
    const pane = page.getByTestId('pane-image')
    await expect(pane.locator('svg[data-art=shot]')).toBeVisible()
    // a burst of moves, each well inside the rest delay, leaves the kind icon up: nothing was asked for
    for (let i = 0; i < 4; i += 1) {
      await field(page).press('ArrowDown')
      expect(await pane.locator('.thumb').count(), `move ${i}`).toBe(0)
    }
    await expect(pane.locator('svg[data-art=shot]')).toBeVisible()
    for (const [q, art] of [['fig1 phosphorus', 'figure'], ['seabirds feedback', 'page']] as const) {
      await search(page, q)
      await expect(pane.locator(`svg[data-art=${art}]`), q).toBeVisible()
    }
    // folders and apps keep their icon
    await search(page, 'reference library')
    await page.waitForTimeout(300)
    await expect(pane.locator('.thumb')).toHaveCount(0)
  })

  test('a row drags out: a drop records the open and hides, a cancel leaves the panel as it was (§8.19)', async ({ page }) => {
    await openDemo(page, 'brask 2025')
    const paper = answer('brask 2025').find((h) => h.title.startsWith('Brask_2025'))!
    const titles = await rows(page).locator('.title').allTextContents()
    const at = titles.indexOf(paper.title)
    expect(at).toBeGreaterThan(0)
    // a drag that ends outside the drop target is a cancel
    await drag(page, rows(page).nth(at), () => page.locator('.hero h1'))
    await expect(field(page)).toHaveValue('brask 2025')
    await expect(page.getByTestId('dock')).toHaveCount(0)
    await expect(page.getByTestId('drop')).not.toContainText(paper.title)
    // the dock appears at the window's foot during a drag, so the target is in view without scrolling
    await drag(page, rows(page).nth(at), () => page.getByTestId('dock'))
    await expect(page.getByTestId('status')).toContainText(`Dropped “${paper.title}”`)
    await expect(page.getByTestId('drop')).toContainText(paper.title)
    await expect(field(page), 'a drop hides: the box is cleared').toHaveValue('')
    // recorded as ↩ is: first under that search now, and the search is in history
    await search(page, 'brask 2025')
    await expect(rows(page).first().locator('.title')).toHaveText(paper.title)
    await field(page).fill('')
    await field(page).press('ArrowUp')
    await expect(field(page)).toHaveValue('brask 2025')
    // the preview image drags out the same way
    await search(page, 'screenshot 2024')
    const shot = await rows(page).first().locator('.title').textContent()
    await drag(page, page.getByTestId('pane-image'), () => page.getByTestId('dock'))
    await expect(page.getByTestId('drop')).toContainText(shot!)
  })
})

test('the site wears the mark’s colours: Crimson links and selection, the tile as the desk (§8.23)', async ({ page }) => {
  for (const scheme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: scheme })
    await openDemo(page, 'tavrin')
    const style = (sel: string, prop: string) => page.locator(sel).first().evaluate((el, p) => getComputedStyle(el).getPropertyValue(p), prop)
    expect(await style('[data-testid=highlight]', 'background-color'), scheme).toBe('rgb(163, 22, 33)')
    const desk = await style('.desk', 'background-image')
    expect(desk, scheme).toContain('linear-gradient')
    if (scheme === 'light') {
      expect(desk).toContain('rgb(163, 22, 33)')
      expect(desk).toContain('rgb(92, 10, 18)')
      expect(await style('.features a', 'color')).toBe('rgb(163, 22, 33)')
    }
  }
})

/** WCAG 2.2 relative luminance and contrast ratio, from sRGB components 0–255. */
function contrast(a: number[], b: number[]) {
  const lum = (c: number[]) => {
    const [r, g, bl] = c.map((v) => {
      const s = v / 255
      return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4
    })
    return 0.2126 * r + 0.7152 * g + 0.0722 * bl
  }
  const [hi, lo] = [lum(a), lum(b)].sort((x, y) => y - x)
  return (hi + 0.05) / (lo + 0.05)
}

for (const scheme of ['light', 'dark'] as const) {
  test(`${scheme}: body and secondary text meet 4.5:1 on their backgrounds`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: scheme })
    const report: string[] = []
    for (const [url, selector] of [
      ['/', '.lede'],
      ['/', '.demo-note'],
      ['/', '.features p'],
      ['/', '.get p.lead'],
      ['/docs/search', '.article p'],
      ['/docs/search', '.sidebar li a'],
      ['/docs/search', '.shot figcaption'],
    ] as const) {
      await page.goto(url)
      const [fg, bg] = await page.locator(selector).first().evaluate((el) => {
        const rgb = (s: string) => s.match(/[\d.]+/g)!.slice(0, 3).map(Number)
        let n: Element | null = el
        let back = 'rgba(0, 0, 0, 0)'
        while (n && /rgba\(.*, 0\)$/.test(back)) {
          back = getComputedStyle(n).backgroundColor
          n = n.parentElement
        }
        return [rgb(getComputedStyle(el).color), rgb(back)]
      })
      const ratio = contrast(fg, bg)
      report.push(`${selector} ${ratio.toFixed(2)}`)
      expect(ratio, `${scheme} ${url} ${selector}`).toBeGreaterThanOrEqual(4.5)
    }
    console.log(`contrast ${scheme}: ${report.join(', ')}`)
  })
}

test('a crawl of every page requests nothing off localhost and finds no dead internal link', async ({ page, baseURL }) => {
  // 8 pages at well under a second each; 60 s means a page hung
  test.setTimeout(60_000)
  const external: string[] = []
  const errors: string[] = []
  page.on('request', (r) => {
    if (!r.url().startsWith(baseURL!) && !r.url().startsWith('data:')) external.push(r.url())
  })
  page.on('console', (m) => m.type() === 'error' && errors.push(`${page.url()}: ${m.text()}`))
  page.on('pageerror', (e) => errors.push(`${page.url()}: ${e.message}`))
  const seen = new Set<string>()
  const queue = ['/']
  const dead: string[] = []
  while (queue.length > 0) {
    const path = queue.shift()!
    if (seen.has(path)) continue
    seen.add(path)
    const res = await page.goto(path)
    if (!res || res.status() !== 200 || (await page.locator('h1', { hasText: 'Page not found' }).count()) > 0) {
      dead.push(path)
      continue
    }
    await page.waitForLoadState('load')
    const links = await page.locator('a[href]').evaluateAll((as) => as.map((a) => (a as HTMLAnchorElement).href))
    for (const href of links) {
      const url = new URL(href)
      if (url.origin !== new URL(baseURL!).origin) continue
      const p = url.pathname
      if (!seen.has(p)) queue.push(p)
    }
  }
  console.log(`crawl: ${seen.size} pages, ${external.length} external requests, ${dead.length} dead links`)
  // the landing page and the seven manual pages the sidebar names
  expect(seen.size).toBe(8)
  expect(external).toEqual([])
  expect(dead).toEqual([])
  expect(errors).toEqual([])
})

test('usable without a pointer, with a visible focus on every stop', async ({ page }) => {
  await page.goto('/?nohistory')
  await expect(page.locator('.demo-note')).toContainText('3,070')
  const focused = () =>
    page.evaluate(() => {
      const el = document.activeElement as HTMLElement
      const s = getComputedStyle(el)
      const panel = el.closest('.panel')
      const ring = panel ? getComputedStyle(panel).boxShadow : 'none'
      return { tag: el.tagName, label: el.getAttribute('aria-label') ?? el.textContent?.trim(), outline: s.outlineStyle, ring }
    })
  await page.keyboard.press('Tab')
  expect((await focused()).label).toBe('Skip to content')
  // every stop until the demo's field shows a focus indicator
  for (let i = 0; i < 10; i += 1) {
    await page.keyboard.press('Tab')
    const f = await focused()
    if (f.label === 'Search the sample index') {
      expect(f.ring).toContain('0px 0px 0px 3px')
      break
    }
    expect(f.outline, `${f.tag} ${f.label}`).not.toBe('none')
  }
  expect((await focused()).label).toBe('Search the sample index')
  await page.keyboard.type('vsc')
  await expect(rows(page).first().locator('.title')).toHaveText(answer('vsc')[0].title)
  await page.keyboard.press('Enter')
  await expect(page.getByTestId('status')).toContainText('Visual Studio Code')
})

test('prefers-reduced-motion stops the selection slide', async ({ browser }) => {
  for (const reducedMotion of ['no-preference', 'reduce'] as const) {
    const context = await browser.newContext({ reducedMotion })
    const page = await context.newPage()
    await openDemo(page, 'tavrin')
    const duration = await page.getByTestId('highlight').evaluate((el) => getComputedStyle(el).transitionDuration)
    expect(duration, reducedMotion).toBe(reducedMotion === 'reduce' ? '0s' : '0.12s')
    await context.close()
  }
})
