---
name: elixir-coder
description: Gives the coder and the reviewer what an Elixir project adds to the loop's rules: mix in a work's directory, what certify runs, libraries, and outside HTTP calls. Read it before writing or reviewing Elixir in a work.
---

# Elixir, for the coder

The loop's rules are in the coder skill. This is how they are kept in an Elixir
project.

- Run mix in the work's directory with `env -C <that directory> mix ...`, because a `cd` does not carry between your commands.
- `just certify` checks the format, a compile with no warnings, and credo. Fix what it names; never silence a warning or a credo check to get green, because the reviewer is shown every change to `mix.exs`, `.credo.exs` and `.code_my_spec/credo_checks`.
- Add a dependency only when the work needs one (`technical_strategy.md`), and commit `mix.lock` with it.
- A record's rules live where the project's data skill says (a changeset, or an Ash resource); a page's in the web skill.

## Example

The failing test is `task-title: criterion 1 saving a task with no title is
refused`. Make it pass, then:

    env -C . mix test test/my_app/tasks_test.exs
    just certify "$(mktemp -d)"

and commit.

## Beside this file

- `technical_strategy.md`: when a work needs a library the project does not have yet.
- `req/clients.md`: when writing an HTTP client for an outside API with Req.
- `req/cassettes.md`: when a test makes an outside HTTP call, for recording it with ReqCassette.

Where the project's files and this one disagree, the project's files win.
