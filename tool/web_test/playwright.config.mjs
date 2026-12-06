import { defineConfig } from '@playwright/test';

export default defineConfig({
  testDir: '.',
  testMatch: '*.spec.mjs',
  timeout: 90_000,
  expect: { timeout: 20_000 },
  workers: 2,
  use: { locale: 'en-US', viewport: { width: 1366, height: 900 } },
  webServer: {
    command: 'node serve.mjs',
    url: 'http://127.0.0.1:4173',
    reuseExistingServer: !process.env.CI,
  },
  projects: [
    { name: 'Chrome', use: { channel: 'chrome', baseURL: 'http://127.0.0.1:4173' } },
    { name: 'Edge', use: { channel: 'msedge', baseURL: 'http://127.0.0.1:4174' } },
    { name: 'Firefox', use: { browserName: 'firefox', baseURL: 'http://127.0.0.1:4175' } },
    { name: 'WebKit', use: { browserName: 'webkit', baseURL: 'http://127.0.0.1:4176' } },
  ],
});
