# CodeMySpec Generators

The standard `mix phx.gen.auth` and `mix cms_gen.*` generators scaffold auth,
multi-tenancy, OAuth integrations and the feedback widget for a Phoenix project.
Use them when a work needs one of these, instead of writing it by hand.

## Generator order

Each generator depends on the previous one's output, so the order is fixed:

1. `mix phx.gen.auth Users User users --live`: authentication with
   registration, login, and session management. Sets up `lib/<app>/users/`.
2. `mix cms_gen.accounts`: multi-tenant accounts with members and
   invitations. Depends on the auth scaffold from step 1.
3. `mix cms_gen.integrations`: OAuth integration scaffolding with
   encrypted token storage. Depends on auth.
4. `mix cms_gen.integration_provider <DisplayName> <key>`: one per OAuth
   provider you need. Depends on `cms_gen.integrations`. See "Integration
   providers" below.
5. `mix cms_gen.feedback_widget`: the CodeMySpec feedback widget with
   screenshot capture. Depends on `cms_gen.integrations`.

## After every generator

Run these in order before moving to the next generator:

1. `mix deps.get`, if the generator added new dependencies.
2. `mix ecto.migrate`, to apply any new migrations the generator produced.
3. `mix compile`, to confirm the project still compiles before continuing.

If any step fails, stop and fix the underlying issue. Don't skip ahead, because
the next generator builds on a broken scaffold.

## Integration providers

Run `mix cms_gen.integration_provider <DisplayName> <key>` once for each OAuth
provider the project needs. The `<key>` is the lowercase identifier;
`<DisplayName>` is the user-facing name used in OAuth UI strings.

    mix cms_gen.integration_provider GitHub github
    mix cms_gen.integration_provider Google google
    mix cms_gen.integration_provider CodeMySpec codemyspec

## When everything is done

Run `mix compile`, `mix ecto.migrate` and `mix test`, then commit the generated
code with the work, because the generators' output is code the reviewer reads.

## After `cms_gen.feedback_widget`: multi-step setup

When `mix cms_gen.feedback_widget` completes, it prints a multi-step setup
procedure to stdout. Follow it: most of those steps are configuration edits you
can make directly. The generator's output is the source of truth for env var
names, config keys, and module paths.

The steps it prints cover:

- Run `mix cms_gen.integration_provider CodeMySpec codemyspec` if not
  already run: the widget depends on it.
- Add `:codemyspec` to `:oauth_providers` and `:integration_providers`
  in `config/config.exs`.
- Add `:codemyspec_url` to `config/config.exs`.
- Add `:codemyspec_url`, `:codemyspec_client_id`, `:codemyspec_client_secret`
  to `config/runtime.exs` reading from env vars (typically
  `CODEMYSPEC_URL`, `CODEMYSPEC_CLIENT_ID`, `CODEMYSPEC_CLIENT_SECRET`,
  but the generator's output is authoritative).
- Add the `<.live_component>` block to `root.html.heex` (not `Layouts.app`:
  `live_component` can't render in dead views).
- `cd assets && npm install html-to-image`.
- Add `import "./screenshot"` to `assets/js/app.js`.

Re-read the config files first and add only what is missing, so running the
steps twice changes nothing.

### Credentials

The `CODEMYSPEC_CLIENT_ID` and `CODEMYSPEC_CLIENT_SECRET` values are made on
the CodeMySpec server (the **Generate Credentials** button on the project's
page), not in the app. Never put them in a commit, because whatever is
committed is read by every agent and lands in the main copy: `config/runtime.exs`
reads them from the environment. Without them the widget compiles cleanly but
feedback fails at runtime, so say so in your commit message.
