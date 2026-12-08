import { defineConfig } from '@playwright/test';

// The journeys, walked in a real browser. `just walk` starts the app on a
// database of the walk's own and names it in BASE_URL.
export default defineConfig({
  testDir: 'tests',
  fullyParallel: false, // a journey's stages run in order
  timeout: 60_000,
  expect: { timeout: 5_000 },
  reporter: [['list']],
  use: {
    baseURL: process.env.BASE_URL,
    trace: 'retain-on-failure',
  },
});
