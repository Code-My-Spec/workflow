---
name: rust-coder
description: Gives the coder and the reviewer what a Rust project adds to the loop's rules: cargo in a work's directory, what certify runs, crates, errors and build time. Read it before writing or reviewing Rust in a work.
---

# Rust, for the coder

The loop's rules are in the coder skill. This is how they are kept in a Rust
project.

- Run cargo in the work's directory with `env -C <that directory> cargo ...`, because a `cd` does not carry between your commands.
- Check your work with `cargo check` while you write, and run the tests the way your framework's skill says. A full build is slow: run the whole suite once, before you commit.
- `just certify` checks the format (`cargo fmt --check`) and clippy with warnings refused. Fix what it names. Never add `#[allow(...)]`, an `#![allow]` or a line in `clippy.toml` to get green, because the reviewer is shown every change to `Cargo.toml`, `clippy.toml`, `rustfmt.toml` and `rust-toolchain.toml`.
- Where the project has `.code_my_spec/architecture/structure.json`, `just certify` also checks every use of a name against it: which module may depend on which, and what each exports. When it names a use of yours, move the code or go through what the other module exports. The structure file is the architect's: never change it in a work to get green.
- The toolchain is the one `rust-toolchain.toml` names. Never change it in a work.
- Add a crate only when the work needs one (`technical_strategy.md`), with `cargo add`, and commit `Cargo.lock` with it. Read the crate's docs at the version you added (`cargo doc -p <crate> --no-deps`, or docs.rs at that version) before calling it: what you remember of a crate is often an older version.
- Return errors with `?` and the project's error type. No `unwrap`, `expect` or `panic!` outside tests and `main`.
- When the compiler refuses a borrow, read the whole message and change who owns the value (clone it, or pass it by value) before reaching for lifetimes or `Rc<RefCell<...>>`.
- Never edit a generated file. Your framework's skill names them.
- Never remove, change or `#[ignore]` a test's `// criterion: "..."`, `// journey: "..."` or `// stage: "..."` lines: `just enforce`, part of certify, fails a latched scenario or stage whose tagged test is gone.

## Example

The failing test is `// task-title: criterion 1 saving a task with no title is
refused`, in `tests/tasks.rs`. Make it pass, then:

    just run "$(mktemp -d)" tasks
    just certify "$(mktemp -d)"

and commit.

## Beside this file

- `technical_strategy.md`: when a work needs a crate the project does not have yet.

Where the project's files and this one disagree, the project's files win.
