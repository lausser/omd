import { defineConfig } from '@playwright/test';

// check_cep test for t/47-check_cep.t: opens the login page of the test site's
// Thruk and looks for "OMD <version>" at the bottom of the login box.
export default defineConfig({
  testDir: './tests',
  timeout: 30000,
  retries: 0,
  use: {
    headless: true,
    viewport: { width: 1280, height: 720 },
  },
  projects: [
    { name: 'chromium', use: { browserName: 'chromium' } },
  ],
});
