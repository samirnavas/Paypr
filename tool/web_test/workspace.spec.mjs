import { expect, test } from '@playwright/test';
import { readFile } from 'node:fs/promises';

async function enableSemantics(page) {
  const placeholder = page.locator('flt-semantics-placeholder').first();
  await placeholder.waitFor({ state: 'attached', timeout: 20_000 });
  await placeholder.evaluate((element) => element.click());
}

test('guest workspace persists across tabs and opens offline', async ({ page, context, request }) => {
  await page.goto('/');
  await enableSemantics(page);
  await page.getByText('Get started', { exact: true }).click();
  await page.getByText('Continue as guest for offline access', { exact: true }).click();
  await page.getByText('Create workspace', { exact: true }).click();
  await page.getByText('Create wallet', { exact: true }).click();
  await page.getByRole('textbox').first().click();
  await page.keyboard.insertText('5.25');
  await page.getByRole('checkbox', { name: 'Groceries & Food' }).click();
  await page.getByText('Save Expense', { exact: true }).click();

  await expect(page.getByRole('banner', { name: /^Overview/ })).toBeVisible();
  await page.getByRole('button', { name: /^Transactions(?: Transactions)?(?: Tab|$)/ }).click();
  const savedExpense = (tab) =>
    tab.getByRole('button', { name: /Groceries & Food.*5\.25/ });
  await expect(savedExpense(page)).toHaveCount(1);
  const search = page.getByRole('searchbox', { name: /Search expenses/ });
  await search.click();
  await search.fill('unmatched search');
  await expect(savedExpense(page)).toHaveCount(0);
  await page.setViewportSize({ width: 420, height: 850 });
  await expect(search).toHaveValue('unmatched search');
  await expect(savedExpense(page)).toHaveCount(0);
  await page.setViewportSize({ width: 1366, height: 900 });
  await expect(search).toHaveValue('unmatched search');
  await expect(savedExpense(page)).toHaveCount(0);

  const second = await context.newPage();
  await second.goto('/');
  await enableSemantics(second);
  await expect(second.getByRole('banner', { name: /^Overview/ })).toBeVisible();
  await second.getByRole('button', { name: /^Transactions(?: Transactions)?(?: Tab|$)/ }).click();
  await expect(savedExpense(second)).toHaveCount(1);
  await second.close();

  await page.waitForFunction(() => navigator.serviceWorker.controller?.scriptURL.endsWith('paypr-service-worker.js'));
  const cacheIsStatic = await page.evaluate(async () => {
    const names = await caches.keys();
    const cache = await caches.open(names.find((name) => name.startsWith('paypr-shell-')));
    const urls = (await cache.keys()).map((key) => new URL(key.url));
    return urls.some((url) => url.pathname === '/sqlite3.wasm') &&
      urls.every((url) => url.origin === location.origin && !url.search && !url.pathname.startsWith('/auth/'));
  });
  expect(cacheIsStatic).toBe(true);

  // Disconnect the origin so that browser offline emulation cannot bypass the worker.
  expect((await request.post('/__paypr_test_network?online=0')).status()).toBe(204);
  try {
    await page.reload();
    await enableSemantics(page);
    await expect(page.getByRole('banner', { name: /^Overview/ })).toBeVisible();
    await page.getByRole('button', { name: /^Transactions(?: Transactions)?(?: Tab|$)/ }).click();
    await expect(savedExpense(page)).toHaveCount(1);
    for (const [format, expected] of [['CSV', '"Total Expense","5.25"'], ['PDF', '%PDF-']]) {
      await page.getByRole('button', { name: 'Export', exact: true }).click();
      const download = page.waitForEvent('download');
      await page.getByText(new RegExp(`Export as ${format}`)).first().click();
      const file = await download;
      expect(file.suggestedFilename()).toMatch(new RegExp(`\\.${format.toLowerCase()}$`));
      expect(await readFile(await file.path(), 'utf8')).toContain(expected);
    }
  } finally {
    await request.post('/__paypr_test_network?online=1');
  }

  await page.setViewportSize({ width: 420, height: 850 });
  await expect(savedExpense(page)).toBeVisible();
});
