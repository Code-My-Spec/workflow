# Fixing an Issue

An issue is one fault, handed in as a work. You fix it on `fix`; the loop then
runs `certify`, a reviewer reads the diff, and the loop lands it with `promote`.

## Procedure

1. **Understand the problem.** Read the issue's text in your first message, and
   the source it points at. Reproduce the fault before changing anything.
2. **Write the test first.** Add a test that fails against the code as it
   stands, unless the work's text says what the check is, because the test is
   what shows the reviewer the fix is real.
3. **Fix the code.** Change the source until the test passes. Fix the cause,
   not the symptom. Change only what the issue names, because the reviewer
   fails a diff that does more than was asked.
4. **Run the whole check.** Run the project's `just certify <dir>`, with an empty
   temporary directory, because certify must pass before review and a red
   certify sends the work straight back to you.
5. **Commit and end your turn.** Commit everything with git, because nothing the
   loop does runs on a dirty tree.

## Regressions: never silence a test

If a fix breaks a test that passed before, that is a regression. Fix it in the
source code, because a silenced test lets the fault land. Specifically:

- **Do not** add `@tag :pending` or `@tag :skip` to a failing test.
- **Do not** weaken an assertion to make a failing test pass.
- **Do not** delete a failing test rather than find out why it broke.

## When a note comes back

A failed `certify`, `review` or `ci` sends the work back to `fix` with its note.
Read the note, change what it says must change, run certify again, and commit.
A note saying `Merging <branch> conflicts` means merge that branch yourself,
resolve the conflict, and commit.
