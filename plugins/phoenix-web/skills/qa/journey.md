# Journeys

A journey is an **end-to-end path a person walks** through the app, cut into
stages. A story is checked criterion by criterion; a journey is checked stage
by stage, in order, in one walk. On `specify` for a journey you get one stage
by its id. You write the test for that stage, as one more step of the journey's
walk, commit it, and end your turn.

The method has three parts, and on a turn you do whichever the stage needs:
plan the walk, walk it in a browser, and codify it as a test.

## Read first

- The journey's stages, as your first message gives them and as
  `.code_my_spec/journeys/<slug>.yml` lists them: each one's `id:`, name and
  what done looks like.
- `test/journeys/`: the journey's test, if earlier stages already have one.
  Extend it; never start a second file for the same journey.
- The router (`lib/<app>_web/router.ex`): the pipeline a route is in decides
  how a test reaches it (`qa-tooling.md`).
- `config/test.exs` and `test/test_helper.exs`: how the project runs
  `phoenix_test` and Playwright (`phoenix_test.md`).

## 1. Plan the walk

Journeys are user paths, not story checklists. Each traces setup, logging in,
the core thing the person came to do, and what they see when it worked.

Before writing the stage, write down for yourself:

- **Who** walks it: which person, with which role.
- **Numbered steps**, concrete: "click Sign up", "fill Email with ...", not
  "register a user".
- **What they see** at the end of the stage: a flash, a row, a page.
- **Prerequisites**: the users and data the walk starts from, and how they
  are made (`qa-tooling.md`, "Building data").

Anti-patterns:

- One journey per story. Journeys cut across stories.
- Abstract steps. "Completes onboarding" is not a step: list the clicks and
  the fields.
- Inventing what done looks like. The stage says it; if the stage is wrong,
  say so in your note rather than testing something else.

## 2. Walk it in a browser

Before codifying a stage whose page you have not seen, walk it as the person
would, with `agent-browser` as SKILL.md says (start the app in the same
command, on its own port, and stop it before the command ends), or with
`vibium_reference.md`. Pick the tool by the route's pipeline: the browser for
`:browser` routes, curl for `:api` routes (the qa skill's `curl.md`). Log in through the
login form.

For each step:

- Do it, then snapshot and check the page changed the way the step says.
- Take a screenshot at the stage's key states (before, after, an error) when
  it helps you or the reviewer; keep it out of the commit unless the work
  asks for it.
- Note anything that deviated, even if it worked in the end.

Anti-patterns:

- Calling a stage met when a step deviated. Record it and judge by the
  outcome the stage names.
- Treating the walk as only what the stage lists: if you see something
  obviously broken on the way, say so in your note.

## 3. Codify the stage

The walk lives in `test/journeys/<journey_name>_test.exs`, one file per
journey, tagged with the journey's slug. Each stage is one plain test, tagged
with the stage's `id:`, in the YAML's order:

```elixir
@moduletag journey: "owner-creates-a-task"

@tag stage: "signs-up"
test "an owner signs up", ctx do
```

The tests run in file order (`--seed 0`). A stage starts from the session the
stage before it kept (`keep/3`), so a failed stage fails the ones after it.
A Credo check flags an extra or misplaced stage, a gap before the last stage
under test. Stages after the last one under test are not flagged: a journey
is built a stage at a time. A journey with no walk is planned, and left alone
while it is written. A scenario is built only when its story file marks it
`enforce: true`. Only the product manager writes story and journey files, and
a work lands no story or journey `.yml` but its own. After the run, a
coverage check fails any stage without a passed test (skipped is not passed). A stage no walk can test comes out of
the YAML. The file runs on either driver: LiveView by default
(`mix test --seed 0 --include journey test/journeys/`), a real Chromium under
`CMS_E2E=1` or a deployed base URL. `phoenix_test.md` shows the layout in
full: the drivers, the stages, and what goes wrong.

For each stage:

1. Translate the steps into `PhoenixTest` calls: `visit/2`, `click_link`,
   `click_button`, `fill_in`, `select`, `choose`, and `assert_has` /
   `refute_has` for what the person sees.
2. Make the data the walk starts from in `setup`, through context functions,
   not `Repo` (`qa-tooling.md`).
3. Log in through the login form, so the stage runs on both drivers.
4. Start from what the stage before it kept (`ctx.conn`) and end with
   `keep/3`; make what the whole walk needs in the file's `setup_all`.
5. Run it with
   `mix test --seed 0 --include journey test/journeys/<journey_name>_test.exs`
   (`just journeys` runs every walk) and see the new stage fail for the
   reason the stage names, as SKILL.md requires, then commit. The walks are
   tagged `journey` and excluded by default: run without `--include journey`,
   a failing stage is skipped and reads as a pass. The gate (`just run`)
   runs them with it too.

Anti-patterns:

- Reaching into internals to get past a step. A stage that cannot be walked
  through the page is a finding: say so, do not paper over it with a
  context call (`test_boundary.md`).
- Hardcoded credentials or ids. Take them from the setup.
- A test never seen to run. A test that has never been red and then green
  proves nothing.

## Pitfalls when one walk runs on both drivers

Found running fifteen journeys on LiveView and in Chromium. Each passes on one
driver and fails on the other.

- **No `<body>` in-process.** An in-process LiveView page is rendered from
  the LiveView's root, without the layout's `<body>`, so
  `assert_has("body", text: ...)` fails in-process and passes in Playwright.
  Assert on a `div` or an id the page renders.
- **A label without `for=`.** `fill_in` finds a field by its label; a
  `<label>` not tied to its input (no `for=` naming the input's id, and not
  wrapping it) breaks `fill_in`. Fix the label: a screen reader is broken
  the same way.
- **`<option>` is hidden to Playwright.** `assert_has("option", text: ...)`
  fails in Playwright because an option inside a closed `<select>` is not
  visible. Assert on the `select`'s chosen value, or on what choosing it
  changed.
- **Flash.** The flash is `#flash-info` / `#flash-error`, each with
  `role="alert"`: `assert_has("#flash-info", text: "Saved")`.
- **A gesture the drivers spell differently.** Put it in one small helper
  with a clause per driver, not an `if` in the walk.
- **No microphone or camera.** Playwright's Chromium refuses
  `getUserMedia`, so a journey that records audio or video runs on LiveView
  only. Say so in your note.

## The journey's slideshow

The owner looks at a journey as a slideshow, at their own pace, not as a
video. Run the walk in the browser with `CMS_JOURNEY_SLIDES_DIR` set:

```sh
CMS_E2E=1 CMS_JOURNEY_SLIDES_DIR=journey_slides MIX_ENV=test \
  mix test --seed 0 --include journey test/journeys/<journey_name>_test.exs
```

`keep/3` saves one screenshot when each stage ends,
`journey_slides/<journey>/01-<test-name>.png` and so on, and writes
`journey_slides/<journey>.html`: the screenshots in stage order, each stage's
test name above its image. The LiveView run takes none, and
with the variable unset nothing is saved.

The slides are evidence, not source: `journey_slides/` is ignored by git.
Never commit them, and keep them out of `test/` and `priv/`.

## Running the walks against a deployed app (UAT)

The same walks run on UAT, so checking UAT starts with every journey and leaves
only what is left over for exploratory QA:

```sh
just journeys-remote https://uat.codemyspec.com
```

It runs `test/journeys/*_test.exs` in the browser, with
`CMS_JOURNEY_BASE_URL` set. Its environment:

| Variable | What it is |
|---|---|
| `CMS_JOURNEY_BASE_URL` | Where the browser goes. `test/test_helper.exs` sets `:phoenix_test, :base_url` from it; unset, the local test endpoint, as always. |
| `CMS_JOURNEY_EMAIL`, `CMS_JOURNEY_PASSWORD` | An existing account on that app with a password set (Settings, "Set a password"). From the environment or the gitignored `envs/test.env`; never in a commit. |

For a walk to run remotely:

- **Visit relative paths** (`JourneyStage.visit(session, "/app")`). A
  path built from `Endpoint.url()` ignores the base URL and goes local.
- **Sign in through the project's steps.** A release has no dev mailbox, so
  the project's fakes branch on `ClientUtils.JourneyRemote.remote?()` to read
  the sign-in link from wherever the deployed app keeps its mail.
- **Name what you create per run.** Rows on UAT are real and stay. Name every
  project, story or other unique value with
  `ClientUtils.JourneyRemote.unique("journey-project")` (time and counter), so a second
  run never collides with the first, and assert on the names this run made,
  never on counts.
- **Do not reach the local database or a fake.** A remote run can set up
  nothing outside the page: a walk that seeds rows through a context, or
  drives a stub, runs only locally.
