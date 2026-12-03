# What a test may reach

A test goes through the surface a person uses, never into internals. The
project's `Boundary` declarations hold part of this line at compile time; the
rest is yours. This is the part of the boundary knowledge that matters to
whoever writes the test.

## The boundaries a generated project has

| Boundary | Where | May depend on | Holds |
|---|---|---|---|
| `<App>` | `lib/<app>/` | its own contexts | Contexts, schemas, `Repo` |
| `<App>Web` | `lib/<app>_web/` | `<App>` | Endpoint, router, LiveViews, controllers |
| `<App>Test` | `test/support/` | `<App>` | `DataCase`, `ConnCase`, fixtures |
| `JourneySteps` | `test/support/journeys/journey_steps/` | `JourneyWorld` | The shared steps: what a person does and sees on each page |
| `JourneyWorld` | `test/support/journeys/journey_world.ex` | `<App>Web` | The fakes for the world outside the app (mail, GitHub) |
| `SpecCase` | `test/support/spec_case.ex` | `<App>Test`, `<App>` | The specs' case and their givens |
| `<App>Specs` | every `test/specs/**/*_test.exs` | `JourneySteps`, `SpecCase` | The specs |
| `<App>Journeys` | every `test/journeys/**/*_test.exs` | `JourneySteps`, `JourneyWorld`, `JourneyCase` | The journey walks |

The specs and the walks are compiled into their boundaries, so the build
refuses one that names the app, a fixture or the database. Any other
`_test.exs` file is in no boundary: nothing stops it calling `Repo` from a
test of a page. The rules below are what stop you.

## The rules

| Writing... | Do | Don't |
|---|---|---|
| A context test | `use <App>.DataCase`, import fixtures, call the context's public functions | Call `Repo` or a private module to check the result |
| A LiveView test | `use <App>Web.ConnCase`, `import Phoenix.LiveViewTest`, act and assert through the page | Call context functions to verify what the action did |
| A journey | Act and assert through `PhoenixTest` on the page; make starting data in `setup` | Reach into a context mid-walk to get past a step |
| A spec | `use SpecCase`, givens in `setup`, the shared steps piped over the session (`specs.md`) | Name the app, a fixture or `Repo`; write a literal name or email |
| Setup in any of them | Drive the page, or call a public context function for state the person does not make here | `Repo.insert!/1`, or seeding the state the criterion is about |
| An assertion in any of them | `assert has_element?(view, ...)`, `assert_has(session, ...)`, `json_response/2` | `assert <App>.Things.get_thing!(scope, id).name == "x"` |

## Why

- **A test of internals passes for the wrong reason.** A row in the database
  is not proof the person sees it, and an agent writing the code will find
  the way to make the row appear without the page.
- **Test support may call anything.** `<App>Test` has deps on `<App>` so
  fixtures can build data. That is fine for setting up; it is the reason a
  spec reaches fixtures only through a given in `SpecCase`, each one proven.
- **The page is the contract.** What the person can see and do is what the
  criterion is about; everything behind the page is free to change.

## Checklist before committing a test

1. Does each action go through something a person can do (a link, a
   button, a form, an API request with the client's headers)?
2. Does each assertion read what the person sees (the page, the response,
   the email that went out)?
3. Is every context call in setup, and for state the person does not make
   on this page?
4. Does the test name carry `<id>: criterion N` (or, for a journey stage,
   `@tag stage: "<id>"` in the journey's file)?
5. Does it fail against the code as it stands, for the reason the
   criterion names?

When a step cannot be done through the surface, that is a finding about the
app: say so in your note rather than reaching past it.
