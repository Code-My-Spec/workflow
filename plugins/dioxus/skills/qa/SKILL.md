---
name: dioxus-qa
description: Gives QA where a test lives and how it runs in a full-stack Dioxus project: one test program, a file per story under tests/stories with a database per test, pages fetched as HTML and forms sent the way the page sends them, and journeys walked in a real browser by Playwright under browser/. Read it before writing or running a test in a Dioxus project.
---

# Dioxus, for QA

The server renders every page to HTML with its data in it, so a story's
criterion is tested by asking the app for the page: no browser. A journey is
walked in a real browser, as a person would.

- All of `tests/` is one test program, started from `tests/main.rs`. A story's tests are one file, `tests/stories/<story_file>.rs`, added to `tests/stories/mod.rs` as `mod <story_file>;`. A journey is two files, below.
- Run one story's tests with `just run "$(mktemp -d)" stories::<story_file>`, and everything with `just run "$(mktemp -d)"`. Never `cargo test`: `just run` names the database and the `server` feature.
- Because it is one program, a test that does not compile stops every test. Before you commit, the program must compile and your new test must fail on an assertion.
- A test is `#[sqlx::test] async fn name(db: PgPool)`, not `#[tokio::test]`: it starts from an empty, migrated database of its own. Put the loop's comment lines directly above `#[sqlx::test]`.
- Write a criterion that is a page someone uses as a person at the app, with `tests/common/`: `browse(&db)` is the app with a browser's cookies; `visit(&browser, "/tasks").await` goes to a page; `.fill_in("Title", "...")` types into the field with that label or placeholder; `.click_button("Add").await` presses the button with those words, sending the form it is in, and arrives where the app sends the browser; `.click_link("Tasks").await` follows a link; `.assert_has("#notice", "Task added.")` and `.refute_has(css, text)` say what the page shows. They chain.
- A page that lacks the field, button or link a test names fails the test with the ones it has, which is a failing assertion, not a compile error: write the test first. `fill_in` is checked when the button is pressed, against that button's form.
- Act and assert through pages only. Set a test up through pages too (`signed_up` signs a new member up and in by their mailed link; `signed_in_by_link` signs an existing one in), or through a helper in `tests/common/` that calls a function in `src/server/`. Never write SQL in a test, and never call `src/server/` or a server function's Rust from one. When a criterion needs a state no page makes, add a helper to `tests/common/` and say so in your note, because the reviewer is shown every change there.
- Assert on what a person reads, by where it shows: `assert_has("#notice", ...)`, `assert_has("h1", ...)`, `assert_has("main", ...)` for anywhere on the page. Match short pieces of text. A visit's `path` is where the browser ended up.
- A members' page visited signed out ends on `/sign-in`: `visit` follows where the app sends the browser, so assert on the visit's `path`.
- A form answers with a notice on the page it leads to: what it did, or the words of its refusal, in `#notice`. That nothing was saved is shown by the page that lists it, not by counting rows.
- `submits(&browser, "/api/<name>", &[(field, value)])` sends fields straight to a form's server function, past the page. Only for what no page lets a person send: a field the page requires left empty, a value the page does not offer. `page(&browser, path)` is a page's raw HTML, for the rare assertion on markup.
- Mail the app sends is kept while testing: `mail_to("member@example.com")` gives that address's mail, oldest first, each with `subject` and `body`; `mailed_link(email)` is the newest sign-in link's address, to `visit`.
- What only the browser does (a counter, a menu opening) is not in the HTML. A story's test checks the rule behind it on the server; a journey's walk does it in the browser.

## Example

Criterion 1 of story `task-title`, scenario id `6y7pe5xs`: `Saving a task with
no title is refused with "title is required".` In `tests/stories/task_title.rs`:

```rust
use crate::common::*;

// task-title: criterion 1 saving a task with no title is refused
// criterion: "6y7pe5xs"
#[sqlx::test]
async fn saving_a_task_with_no_title_is_refused(db: PgPool) {
    let browser = browse(&db).await;
    signed_up(&browser, "member@example.com").await;
    visit(&browser, "/tasks")
        .await
        .fill_in("Title", "")
        .click_button("Add")
        .await
        .assert_has("#notice", "title is required")
        .assert_has("main", "No tasks yet");
}
```

## Journeys

A journey is walked in a real browser against the app as built, on a new,
empty database of the walk's own.

- The walk is `browser/tests/<journey-slug>.spec.ts`, Playwright: one `test` per stage, titled with the stage's id, in the journey's order, all on one page so each stage starts where the last ended. `browser/tests/first-visit.spec.ts` is the pattern; copy its top.
- The loop's test for a stage is Rust, in `tests/journeys/<journey_slug>.rs` (added to `tests/journeys/mod.rs` as `mod <journey_slug>;`), whose first line is `// journey: "<journey-slug>"`: a plain `#[test]` that is one call, `common::walk("<journey-slug>", &[<every stage's id up to and including this one>])`. Put the loop's comment lines directly above `#[test]`; `just enforce` reads them.
- A stage's test walks that stage alone. It starts from the **given** for the stage before it: `src/server/givens.rs` leaves the database as the walk leaves it after that stage, through the app's own functions, and the spec file's `beforeAll` picks it up with `startsWhereGiven`. So each stage has three parts, written in this order: its `test` in the spec file, its Rust test, and, once it passes, its given, which the next stage's test starts from.
- A given makes its journey's stages in order and stops after the one asked for. It calls the functions the pages call (`users::register`, not SQL), sends the mail the walk would have sent, and answers each signed-in person's email with the address they stand on, and any address the walk kept in `links`. So a stage may need from an earlier stage only: a name the spec file fixes, the page a person stands on, or an address in `links`.
- A given is wrong when the next stage fails from it but passes in `just walk tests/<journey-slug>.spec`, which walks from nothing and uses no given. Run that walk before you commit a stage.
- Before you commit, the stage's Rust test must have failed in the walk, at the new stage.
- Find things as a person does: `getByRole('button', { name: 'Add' })`, `getByPlaceholder('Title')`, `getByText(...)`, or an `id`. Assert with `expect(...)`, which waits. Never wait for a length of time.
- A form and a link work as soon as the page shows. Before using what only the browser does (a button that changes the page in place), `await awake(page)`.
- `browser/world.ts` holds what walks share: `signsUp(page, name, email)` signs a person up and in by the link the app mails, `signsIn(page, email)` signs them in again by a new link, `mailedLink(page.request, email)` is the newest sign-in link mailed to them, `startsWhereGiven(journey, pages, links)` starts a walk after the stage a test names. Add a helper there when two journeys need the same steps.
- Run one journey's stage tests with `just run "$(mktemp -d)" journeys::<journey_slug>`. To watch a walk by itself: `just walk tests/<journey-slug>.spec`. A failing walk leaves the app's log as `.walk-server-<port>.log` and Playwright's trace under `browser/test-results/`.
- `just demo <dir>` shows the owner a screenshot of the page each stage ends on. End a stage on the page that shows what it did.

Stage `adds-a-task` of journey `first-tasks`, the second stage. In
`browser/tests/first-tasks.spec.ts`:

```ts
test('adds-a-task', async () => {
  await page.goto('/tasks');
  await page.getByPlaceholder('Title').fill('Call the plumber');
  await page.getByRole('button', { name: 'Add' }).click();
  await expect(page.locator('#notice')).toHaveText('Task added.');
  await expect(page.getByText('Call the plumber')).toBeVisible();
});
```

In `tests/journeys/first_tasks.rs`:

```rust
// journey: "first-tasks"
use crate::common;

// first-tasks: stage 2 adds a task
// stage: "adds-a-task"
#[test]
fn the_member_adds_a_task() {
    common::walk("first-tasks", &["signs-up", "adds-a-task"]);
}
```

Its given, in `src/server/givens.rs`, with `"first-tasks" => first_tasks(db, stage).await` added to `after`:

```rust
async fn first_tasks(db: &PgPool, stage: &str) -> Result<Start> {
    let mut start = Start::default();
    // signs-up
    let member = users::register(db, "A Member", "member@example.com").await?;
    login_links::send(db, &member).await?;
    users::confirm(db, &member).await?;
    start.signed_in.insert(member.email.clone(), "/".into());
    if stage == "signs-up" {
        return Ok(start);
    }
    // adds-a-task
    tasks::add(db, &member, "Call the plumber").await?;
    start.signed_in.insert(member.email.clone(), "/tasks".into());
    if stage == "adds-a-task" {
        return Ok(start);
    }
    refuse(&format!("no given after {stage} of first-tasks"))
}
```

Where the project's files and this one disagree, the project's files win.
