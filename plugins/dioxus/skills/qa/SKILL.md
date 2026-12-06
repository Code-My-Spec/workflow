---
name: dioxus-qa
description: Gives QA where a test lives and how it runs in a full-stack Dioxus project: one test program, a file per story under tests/stories, a database per test, pages fetched as HTML and forms sent the way the page sends them. Read it before writing or running a test in a Dioxus project.
---

# Dioxus, for QA

The server renders every page to HTML with its data in it, so a page is tested
by asking the app for it. No browser is needed.

- All of `tests/` is one test program, started from `tests/main.rs`. A story's tests are one file, `tests/stories/<story_file>.rs`, added to `tests/stories/mod.rs` as `mod <story_file>;`. A journey is `tests/journeys/<slug>.rs`, added to `tests/journeys/mod.rs` (make that file, and `mod journeys;` in `tests/main.rs`, for the first one).
- Run one story's tests with `just run "$(mktemp -d)" stories::<story_file>`, and everything with `just run "$(mktemp -d)"`. Never `cargo test`: `just run` names the database and the `server` feature.
- Because it is one program, a test that does not compile stops every test. Before you commit, the program must compile and your new test must fail on an assertion.
- A test is `#[sqlx::test] async fn name(db: PgPool)`, not `#[tokio::test]`: it starts from an empty, migrated database of its own. Put the loop's comment lines directly above `#[sqlx::test]`.
- Write a criterion that is a page someone uses with the helpers in `tests/common/`: `browse(&db)` is the app with a browser's cookies, `page` fetches a page as HTML, `submits` sends a form and answers with the page the form leads to.
- Send a form to its server function's address, `/api/<name>`, with one field per input name. A form whose server function does not exist yet answers 404 or 405, which is a failing assertion, not a compile error.
- Act and assert through pages only. Set a test up through pages too (`signed_up` signs a new member up and in by their mailed link; `signed_in_by_link` signs an existing one in), or through a helper in `tests/common/` that calls a function in `src/server/`. Never write SQL in a test, and never call `src/server/` or a server function's Rust from one. When a criterion needs a state no page makes, add a helper to `tests/common/` and say so in your note, because the reviewer is shown every change there.
- Assert on what a person reads: the words, a field's value, a link's address. Dioxus puts `<!--node-id-->` markers and `data-node-hydration` attributes in the HTML and escapes `&` as `&amp;`, so match short pieces of text, not whole lines of markup. Never match a bare tag: `<li` is also the start of `<link`.
- A members' page fetched signed out answers 303 to `/sign-in`: assert on `browser.get(address).await` and its `location` header, since `page` gives only the text.
- A form answers with a notice on the page it leads to: what it did, or the words of its refusal. `submits` gives that page, so assert on its text. That nothing was saved is shown by the page that lists it, not by counting rows.
- `just demo <dir>` shows the owner each journey stage as a screenshot of the last page its test fetched with `page`. End a stage's test on the page that shows what the stage did.
- Mail the app sends is kept while testing: `mail_to("member@example.com")` gives that address's mail, oldest first, each with `subject` and `body`. Take a mailed link from the body and fetch it with `page`.
- What only the browser does (a counter, a menu opening, going to another page after a form) is not in the HTML. Look at it with `agent-browser` as the qa skill says, and test the rule behind it on the server.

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
    let refused = submits(&browser, "/api/add_task", &[("title", "")]).await;
    assert!(refused.contains("title is required"), "{refused}");
    assert!(page(&browser, "/tasks").await.contains("No tasks yet"));
}
```

Where the project's files and this one disagree, the project's files win.
