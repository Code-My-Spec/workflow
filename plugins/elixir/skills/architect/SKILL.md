---
name: elixir-architect
description: Gives the architect how an Elixir project's structure file is written and checked: modules by namespace, the `:structure` compiler, and the command that runs the check. Read it before writing or changing the structure file of an Elixir project.
---

# Elixir, for the architect

- Name a module of the structure file by its top Elixir module, and place code by `namespaces`: `{"name": "MyApp.Billing", "namespaces": ["MyApp.Billing"]}`. Paths are rarely needed.
- A Phoenix app usually starts as: one module for each context (`MyApp.Accounts`, `MyApp.Billing`), exporting the context module and the schemas others pass around; one for the web layer (`MyAppWeb`, exporting `MyAppWeb.*`), which may depend on the contexts; and one for the root (`MyApp`: `MyApp.Repo`, `MyApp.Application`, `MyApp.Mailer`), which contexts may depend on. Keep the web layer one module until its code shows a seam.
- No context depends on the web layer. A context that needs to tell the page something broadcasts; it never calls `MyAppWeb`.
- Test support modules (`test/support`) are compiled in the test environment and are judged: give them a module of their own (`MyApp.DataCase`, `MyAppWeb.ConnCase`, fixtures) that may depend on what it sets up.

## The check

The check reads the references the compiler records, so the project compiles
with the `:structure` compiler, from `client_utils` (v0.7.10 or later):

    # mix.exs, in project/0
    compilers: [:structure] ++ Mix.compilers(),

Where the project already lists compilers, put `:structure` before `:elixir`.
In a survey, add that line if it is missing, and move the `client_utils`
dependency to the newest tag if it is older. Change nothing else in `mix.exs`.

Run it in the work's directory:

    MIX_ENV=test mix compile --force
    MIX_ENV=test mix client_utils.structure

It prints each violation with its file and line, and exits 1 when there is
one. `just static`, which certify runs, runs the same check whenever the
structure file is there.

To see what really uses what before you draw modules, write a first file with
one module per top namespace, allowing nothing, and read the `not-allowed`
lines: each is a real dependency.
