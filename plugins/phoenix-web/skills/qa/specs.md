# Specs

Read this when the project has a `test/specs` folder and the criterion is a
page someone uses. A spec is a plain ExUnit test that reads as the criterion.
Read the project's own `.code_my_spec/knowledge/test/journeys.md` first where
it has one: it names this project's givens and steps.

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

## Rules

- One file per story or page in `test/specs`, one `describe` per starting state.
- The given is the `describe`'s `setup` list. Use only the givens `SpecCase` has. Each test already gets a `conn`, a `name` and an `email` nobody else has: never write a literal name or email.
- When and then are functions in `test/support/journeys/journey_steps/`, piped over the session. A step that acts is a verb (`opens_the_app`); a step that checks is a state (`asked_for_a_project`). Use the steps there before writing one.
- A new step goes in the module for its page. It takes the session and what a person sees or types, returns the session, and reaches the app only through the screen. It is shared with the journey walk, so it must work in a real browser too.
- Where a link or button goes is checked by clicking it and seeing where the person lands, never by reading its `href`.
- Check every outcome on the screen. "Nothing was saved" is: open the page again and see the same state.
- Tag the test `@tag criterion: "<id>"` with the scenario's id from the story file, and keep `<work id>: criterion N` in its name as for any test.
- A new given goes in `SpecCase`, with one spec tagged `@tag given: :<name>` that shows it lands where the walked steps land.
- A criterion with no page (a function, an endpoint) is an ordinary test beside the code, not a spec.

## What stops you

The checks come from the `client_utils` package: the `ClientUtils.Check.WalkReach`
lint check, and `ClientUtils.SpecCriteria`, which the project's
`test/spec_criteria_test.exs` uses. With the project's Boundary they refuse a spec or step that names the
app's modules, a fixture or the database directly; that uses `rescue`, `try`,
`apply`, app config or a literal `@example.com` address; that carries a
criterion id no story has; or that adds a given nobody proved. If one of them refuses your test, the
fix is a step or a given, never a way around the check.
