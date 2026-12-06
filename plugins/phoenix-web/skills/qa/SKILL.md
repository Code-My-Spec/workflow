---
name: phoenix-web-qa
description: Gives QA the rules for testing a Phoenix page: specs in test/specs, journeys, PhoenixTest and LiveViewTest, the browser, and what a test may reach. Read it before writing the test for any criterion or stage that is a page.
---

# Phoenix pages, for QA

- Write a criterion that is a page someone uses as a spec in `test/specs/`, from the project's givens and shared steps (`specs.md`), because a spec reads as the criterion and reaches the app only the way a person does.
- A journey stage goes in the journey's one file under `test/journeys/` (`journey.md`).
- Act and assert through the page, never the database (`philosophy.md`, `test_boundary.md`).

## Example

Criterion 3 of story `onboarding`, scenario id `6y7pe5xs`: `Naming the project
lands them on the overview, with that project.`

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
is on the screen.

## Beside this file

- `specs.md`: before writing the test for any criterion that is a page, for the spec format, its givens, its shared steps and what the checks refuse.
- `philosophy.md`: before writing a Phoenix test, for acting and asserting through the page and not the database.
- `qa-tooling.md`: when a criterion needs a login, seed data, or a choice between the browser and curl.
- `test_boundary.md`: before committing any test, for what a test may reach and what it may not.
- `liveview_testing.md`: when a criterion is a LiveView, for the `Phoenix.LiveViewTest` calls.
- `journey.md`: when you are given a stage of a journey, for planning, walking and codifying it.
- `phoenix_test.md`: when writing a journey test, for the `PhoenixTest` calls, its layout here, and when to use Playwright.
- `vibium_reference.md`: when you drive a browser with `vibium` instead of `agent-browser`.

Where the project's files and this one disagree, the project's files win.
