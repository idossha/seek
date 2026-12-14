/**
 * Headless browser tests for the website (tests/browser/). Chromium runs headless only: no test opens
 * a window on the screen (AGENTS.md rule 2 applies to the site too), and there is no headed project.
 * The server is `vitepress preview` of the production build in .vitepress/dist, on a port hashed from
 * this checkout's path, so a server left by another clone is never reused under this run's name.
 * Run `npm run build` first; `npm test` does both.
 */
import { defineConfig } from '@playwright/test'
import { createHash } from 'node:crypto'

const PORT = 20000 + (parseInt(createHash('sha1').update(import.meta.dirname).digest('hex').slice(0, 6), 16) % 20000)

export default defineConfig({
  testDir: 'tests/browser',
  outputDir: 'test-results',
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  reporter: process.env.CI ? 'line' : 'list',
  // A page here renders in well under a second; 15 s means something hung, not something slow.
  timeout: 15_000,
  use: {
    baseURL: `http://localhost:${PORT}`,
    headless: true,
    // Pinned so a test reads the same layout on every machine: the panel's wide mode needs ≥ 1100 px.
    viewport: { width: 1280, height: 900 },
    colorScheme: 'light',
    reducedMotion: 'no-preference',
  },
  projects: [{ name: 'chromium', use: { browserName: 'chromium' } }],
  webServer: {
    command: `npx vitepress preview --port ${PORT}`,
    url: `http://localhost:${PORT}/`,
    reuseExistingServer: false,
    // vitepress preview starts in about a second; 30 s covers a cold npx on CI.
    timeout: 30_000,
  },
})
