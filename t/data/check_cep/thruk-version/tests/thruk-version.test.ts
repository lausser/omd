import { test, expect } from '@playwright/test';

// THRUK_URL and EXPECTED_VERSION come from `check_cep --environ`.
test('thruk login page shows the installed OMD version', async ({ page }) => {
  const url = process.env.THRUK_URL;
  const version = process.env.EXPECTED_VERSION;
  if (!url || !version) {
    throw new Error('THRUK_URL and EXPECTED_VERSION must be set with --environ');
  }
  await page.goto(url);
  await expect(page.locator('body')).toContainText('OMD ' + version);
});
