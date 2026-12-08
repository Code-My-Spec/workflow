// The pattern for a journey: one file named for it, one test per stage,
// titled with the stage's id, sharing one page so each stage starts where
// the last one ended, or where the app's given for the stage before puts it.
import { test, expect, type Page } from '@playwright/test';
import { awake, signsUp, slide, startsWhereGiven } from '../world';

test.describe.configure({ mode: 'serial' });

const member = 'member@example.com';

let page: Page;
test.beforeAll(async ({ browser }) => {
  page = await browser.newPage();
  await startsWhereGiven('first-visit', { [member]: page });
});
test.afterEach(async ({}, info) => slide(page, info));

test('signs-up-by-a-mailed-link', async () => {
  await signsUp(page, 'A Member', member);
  await expect(page.locator('#notice')).toHaveText('Signed in.');
  await expect(page.locator('#member')).toHaveText(`Signed in as ${member}`);
});

test('the-page-wakes-up', async () => {
  await awake(page);
  await page.locator('#counter').click();
  await expect(page.locator('#counter')).toHaveText('Clicked 1 times');
});
