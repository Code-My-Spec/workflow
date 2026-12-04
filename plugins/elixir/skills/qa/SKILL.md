---
name: elixir-qa
description: Gives QA what an Elixir project adds to the loop's rules: where an ExUnit test lives, how it is named and tagged, outside calls and flaky tests. Read it before writing a test in an Elixir project.
---

# Elixir, for QA

The loop's rules are in the qa skill. This is how they are kept in an Elixir
project.

- Tests are ExUnit, under `test/` of the work's project, in files ending `_test.exs`.
- The test's name carries `<id>: criterion N`. Tag it `@tag criterion: "<scenario id>"` when your first message gives the scenario's id.
- A journey stage is one test tagged `@tag stage: "<stage id>"`, in the journey's one file under `test/journeys/`, tagged `@moduletag journey: "<slug>"`, in the YAML's order.
- Run one file with `env -C <the work's directory> mix test <file>`, and see it fail for the reason the criterion names before you commit.
- Never use `Process.sleep`, `rescue`, `try` or `apply` in a test to get past something, because the project's credo checks refuse them and the reviewer is shown any change to those checks.

## Example

```elixir
@tag criterion: "6y7pe5xs"
test "task-title: criterion 1 saving a task with no title is refused", %{conn: conn} do
  # act and assert the way the framework's qa skill says
end
```

## Beside this file

- `cassettes.md`: when a test goes through code that calls an outside service, for recording the real answer and replaying it.
- `flakes.md`: when a test passes and fails on the same code.

## Legacy: SexySpex

An older project may still have `test/spex/**/*_spex.exs` files, run by
`mix spex`. Each is one criterion written in a macro DSL: `spex "..."` holds
`scenario "..."` blocks, and each scenario holds `given_`, `when_` and `then_`
blocks that pass a context map along. They `use <App>Spex.Case` and take their
setup from shared givens in `test/support/`.

- Never write a new one. A page criterion is a spec.
- Read one to learn what a criterion was checking, not how to check it: many reach the database or a fixture where a spec must use the screen.
- When your criterion already has one, write the spec and delete that spex file in the same commit, so the criterion has one test.
- Leave the rest alone. They still run, and another work will replace them.

Where the project's files and this one disagree, the project's files win.
