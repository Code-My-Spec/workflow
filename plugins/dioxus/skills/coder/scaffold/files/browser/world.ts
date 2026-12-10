// What every journey's walk shares.
import type { APIRequestContext, Page, TestInfo } from '@playwright/test';

// The newest sign-in link mailed to `email`, from the mail the app keeps
// while developing (/dev/mailbox).
export async function mailedLink(request: APIRequestContext, email: string): Promise<string> {
  const mailbox = await (await request.get('/dev/mailbox')).text();
  for (const mail of mailbox.split('<article>').slice(1)) {
    const link = mail.match(/https?:\/\/[^\s<]+\/sign-in\/[0-9a-f]+/);
    if (mail.includes(`To: ${email}<`) && link) return link[0];
  }
  throw new Error(`no sign-in link mailed to ${email}`);
}

// Signs `email` up and in by the link the app mails, as a person does.
export async function signsUp(page: Page, name: string, email: string) {
  await page.goto('/sign-up');
  await page.getByPlaceholder('Name').fill(name);
  await page.getByPlaceholder('Email').fill(email);
  await page.getByRole('button', { name: 'Sign up' }).click();
  // The form's answer, so the mail is sent before it is looked for.
  await page.locator('#notice').waitFor();
  await page.goto(await mailedLink(page.request, email));
  await page.getByRole('button', { name: /^Sign in as/ }).click();
}

// Waits until the page has woken up in the browser. A form or a link works
// before that; a button that changes the page in place does not.
export async function awake(page: Page) {
  await page.locator('html[data-awake]').waitFor();
}

// With SLIDES_DIR set (`just demo`), a walk leaves a screenshot of each
// stage's last page there, named <journey>/<nn>-<stage>.png: what the owner
// looks at to approve.
const slides: Record<string, number> = {};
export async function slide(page: Page, info: TestInfo) {
  const dir = process.env.SLIDES_DIR;
  if (!dir) return;
  const journey = info.file.replace(/^.*\//, '').replace(/\.spec\.ts$/, '');
  const n = (slides[journey] = (slides[journey] ?? 0) + 1);
  await page.screenshot({ path: `${dir}/${journey}/${String(n).padStart(2, '0')}-${info.title}.png`, fullPage: true });
}
