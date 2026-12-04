---
name: qa
description: Gives QA the rules for a test, how to name it so the loop finds it for its criterion, where it lives and why it must fail first. Read it when writing the test for a criterion or stage, when specifying a story or journey, or on finding that a criterion is already met.
---

# QA

These are the rules for the one test QA writes for each criterion or stage. For
the loop, the roles and the step order, see the codemyspec skill.

## Your turn

On `specify` you get one criterion of a story, by number (or one stage of a
journey, by its id). Write one test for it, commit it with git, and end your turn. The loop
then runs the project's `just run <dir>` (`run`), and a coder makes the test
pass (`work`).

## Rules

- Put the text `<id>: criterion N` in the test's name, with the work's id and the criterion's number, because the loop finds a criterion's tests only by that text and sends QA after the first number with none. A journey stage is instead one test tagged `@tag stage: "<stage id>"`, in the journey's one file under `test/journeys/` (tagged `@moduletag journey: "<slug>"`), in the YAML's order (`phoenix/journey.md`).
- Put the test under the `test/` folder of the work's project (the checkout's root, or the directory the work names as its project), because the loop reads names only from files there.
- Write a criterion that is a page someone uses as a spec in `test/specs/`, from the project's givens and shared steps (`phoenix/specs.md`), because a spec reads as the criterion and reaches the app only the way a person does.
- Make the test fail against the code as it stands, because only a test that fails first shows that its passing is new work. A new test that passes at once sends you back to `specify`.
- Test this work's criteria only, as your first message gives them, and nothing from another `.code_my_spec/stories/*.yml` in the checkout, because those are other works'.
- Never weaken or twist a test to make it fail, because a test that asserts the wrong thing passes the wrong code.
- Commit everything you change before your turn ends, because nothing the loop does runs on a dirty tree.
- Never commit a scratch file or a path `.gitignore` names, and never `git add -f`, because the next run rewrites it, the tree goes dirty and the work stops. If you did, take it out with `git rm --cached <path>` and commit that.

## When a criterion is already met

If the code already does what the criterion asks, keep the honest test: write
it, commit it, then call `decide` with pass and a note saying it was already met
and why. The criterion counts as met only once that committed test passes;
calling it met with no test committed sends you back to write one. The reviewer
is shown each criterion you called already met.

## A story with a page

When a criterion is a page someone uses, look at it in a real browser with
`agent-browser`: `open <url>`, `snapshot -i` for what is on the page and its
refs, `fill <ref> <text>`, `click <ref>`, and `eval <js>` for what a snapshot
does not show. Nothing is running for you: in the same command as your browser
steps, start the app in the background with `&` on a port of its own, wait until
it answers, and kill it before the command ends, because a server left running
holds the port for the next agent. Use no redirection, because your shell
refuses `>` to a file.

## Example

Criterion 3 of story `onboarding`, scenario id `6y7pe5xs`: `Naming the project
lands them on the overview, with that project.` It is a page, so it is a spec
(`phoenix/specs.md`):

```elixir
defmodule MyAppWeb.Specs.OnboardingTest do
  use SpecCase, async: true

  import JourneySteps.Onboarding

  describe "signed in, with an account and no project" do
    setup [:a_signed_in_user, :their_account]

    @tag criterion: "6y7pe5xs"
    test "onboarding: criterion 3 naming the project lands them on the overview",
         %{conn: conn, name: name} do
      conn |> opens_the_app() |> names_the_project(name) |> on_the_overview() |> has_project(name)
    end
  end
end
```

The `describe` is the given, the steps are the when and then, and every check
is on the screen. It lives in `test/specs/`, and fails first because the app
does not yet show the overview. Commit it and end your turn.

A criterion with no page (a function, an endpoint) is an ordinary test beside
the code it tests, with the same `<id>: criterion N` in its name.

## Beside this file

- `phoenix/specs.md`: before writing the test for any criterion that is a page, for the spec format, its givens, its shared steps and what the checks refuse.
- `curl.md`: when a criterion is an endpoint with no page, such as an API route or a webhook.
- `phoenix/philosophy.md`: before writing a Phoenix test, for acting and asserting through the page and not the database.
- `phoenix/qa-tooling.md`: when a Phoenix criterion needs a login, seed data, or a choice between the browser and curl.
- `phoenix/cassettes.md`: when a test goes through code that calls an outside service, for recording the real answer and replaying it.
- `phoenix/flakes.md`: when a test passes and fails on the same code.
- `phoenix/test_boundary.md`: before committing any Phoenix test, for what a test may reach and what it may not.
- `phoenix/liveview_testing.md`: when a criterion is a LiveView, for the `Phoenix.LiveViewTest` calls.
- `phoenix/journey.md`: when you are given a stage of a journey, for planning, walking and codifying it.
- `phoenix/phoenix_test.md`: when writing a journey test, for the `PhoenixTest` calls, its layout here, and when to use Playwright.
- `phoenix/vibium_reference.md`: when you drive a browser with `vibium` instead of `agent-browser`.

## Read next

1. The folder beside this SKILL.md named for the project's framework, if there is one.
2. The project's `.code_my_spec/skills/`, and `.code_my_spec/knowledge/<skill>/` for each skill you read.

Where the project's files and this one disagree, the project's files win.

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
