import { defineConfig } from '@playwright/test'

const baseURL = 'http://127.0.0.1:4189'
export default defineConfig({
  testDir: './tests/e2e',
  workers: 1,
  use: { baseURL, browserName: 'chromium', trace: 'retain-on-failure' },
  projects: [1440, 390, 320].map(width => ({
    name: 'width-' + width, use: { viewport: { width, height: 900 } },
  })),
  globalSetup: './tests/preview.mjs',
})
