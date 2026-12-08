---
name: rust-qa
description: Gives QA what a Rust project adds to the loop's rules: where a test lives, how it is named and tagged in comments, how a journey's stages are written, and what a test may not do. Read it before writing a test in a Rust project.
---

# Rust, for QA

The loop's rules are in the qa skill. This is how they are kept in a Rust
project.

- The loop's tests are integration tests: files under `tests/` of the work's project, run by `cargo nextest`. Your framework's skill says which file and how to run it. A unit test inside `src/` is the coder's own and never counts for a criterion.
- A Rust function name cannot hold the loop's text, so it goes in comments directly above the test: one line `// <id>: criterion N <what it shows>`, and one line `// criterion: "<scenario id>"` when your first message gives the scenario's id. Write both exactly so, because the loop and CI find the test by that text.
- Name the function for what it shows, and give every tagged test in a file its own name.
- A journey is one file, `tests/journeys/<slug>.rs`, with the line `// journey: "<slug>"` at its top. A stage is one test under two lines, `// <slug>: stage N <what it shows>` (N from 1, in the YAML's order) and `// stage: "<stage id>"`.
- `just enforce`, part of certify, fails a latched scenario or stage with no test that runs carrying its tag: the tag lines must be `//` comments directly above the test's `#[...test]` attribute, and a test under `#[ignore]` does not count.
- Every test runs in its own process with nothing left from another. A stage's test therefore replays the stages before it: write each stage's steps as a function in the file, and have stage three call the steps of one and two before its own.
- Shared helpers go in `tests/common/`. The reviewer is shown every change there.
- See the test fail for the reason the criterion names before you commit. A test that does not compile has not failed for that reason: assert on what the app answers today.
- Never use `sleep`, `#[ignore]`, `#[should_panic]`, `#[allow(...)]` or `catch_unwind` in a test to get past something. Wait on the thing itself, with a deadline.

## Example

```rust
// task-title: criterion 1 saving a task with no title is refused
// criterion: "6y7pe5xs"
#[tokio::test]
async fn saving_a_task_with_no_title_is_refused() {
    // act and assert the way the framework's qa skill says
}
```

A journey's file:

```rust
// journey: "first-task"
mod common;

async fn sign_up(app: &common::App) { /* stage one's steps */ }

// first-task: stage 1 a visitor signs up
// stage: "sign-up"
#[tokio::test]
async fn a_visitor_signs_up() {
    let app = common::start().await;
    sign_up(&app).await;
}

// first-task: stage 2 the member adds a task
// stage: "add-task"
#[tokio::test]
async fn the_member_adds_a_task() {
    let app = common::start().await;
    sign_up(&app).await;
    // this stage's own steps and what it shows
}
```

Where the project's files and this one disagree, the project's files win.
