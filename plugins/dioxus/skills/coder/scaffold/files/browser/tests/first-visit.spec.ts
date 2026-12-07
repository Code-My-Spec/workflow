// The pattern for a journey: one file named for it, one test per stage,
// titled with the stage's id, sharing one page so each stage starts where
// the last one ended.
import { test, expect, type Page } from '@playwright/test';
import { awake, signsUp, slide } from '../world';

test.describe.configure({ mode: 'serial' });

let page: Page;
test.beforeAll(async ({ browser }) => {
  page = await browser.newPage();
});
test.afterEach(async ({}, info) => slide(page, info));

test('signs-up-by-a-mailed-link', async () => {
  await signsUp(page, 'A Member', 'member@example.com');
  await expect(page.locator('#notice')).toHaveText('Signed in.');
  await expect(page.locator('#member')).toHaveText('Signed in as member@example.com');
});

test('the-page-wakes-up', async () => {
  await awake(page);
  await page.locator('#counter').click();
  await expect(page.locator('#counter')).toHaveText('Clicked 1 times');
});
