# Starting an Ash project

For a project with an empty repository. Run at the repository's root, in this
order, compiling and committing after each.

1. The app, with Phoenix and Ash. The two archives first, once per machine:

       mix archive.install hex igniter_new --force
       mix archive.install hex phx_new --force
       mix igniter.new <app> --with phx.new --yes --install ash,ash_phoenix,ash_postgres,ash_authentication,ash_authentication_phoenix

   Where the path to the repository has a space in it, `picosat_elixir` does
   not compile and the run stops after `phx.new`. Then put
   `{:simple_sat, "~> 0.1"}` in `mix.exs` in its place, run `mix deps.get`, and
   run the installers again: `mix igniter.install ash,ash_phoenix,ash_postgres,ash_authentication,ash_authentication_phoenix --yes`.

2. A sign-in strategy: `mix ash_authentication.add_strategy magic_link`.
3. The database: `mix ash.setup`.
4. CodeMySpec's pieces (health route, release scripts, deploy files, workflow callers). Keep `--only dev,test`, without which its `igniter` dependency clashes with the app's:

       mix igniter.install code_my_spec_app --only dev,test --yes

   `mix igniter.install` exits 0 when it cannot find a package: check that `lib/<app>/release.ex` was written.
5. Credo, which certify runs: `mix igniter.install credo --only dev,test --yes`.
6. The dependencies the shared recipes and the test support need, in `mix.exs`: `client_utils`, `phoenix_test`, `sexy_spex`, `boundary`, and `{:yaml_elixir, "~> 2.11"}` with no `only:` (Ash's reactor needs it in every env). Take the versions and the `compilers:` and `spex:` settings from a project that already runs on the loop.
7. `.credo.exs`, from `scaffold/credo.exs` beside this file: the credo installer writes none. Then make `mix credo --strict` pass on the generated code: it fails on the installers' TODO comments, modules with no `@moduledoc`, and unaliased nested modules.
8. Boundaries. An Ash app's core names its web layer (AshAuthentication's senders use verified routes), so:

       # lib/<app>.ex
       use Boundary, top_level?: true, deps: [], check: [out: false], exports: :all
       # lib/<app>_web.ex
       use Boundary, top_level?: true, deps: [<App>], exports: :all

   `SpecCase`, `JourneyCase` and `JourneyWorld` take `deps: [<App>, <App>Web]`.
9. The test support the web qa skill expects: `SpecCase`, `JourneyCase`, the shared steps and givens under `test/support/`, with each given made through a code interface or the generators (the ash qa skill's `test_data.md`).
10. The `justfile`, from `scaffold/justfile` beside this file. It overrides `static`, not `certify`: the shared `ci` and `certify` both run `static`, so `mix ash.codegen --check` goes there. It names no shared variable, so it parses before `mix deps.get` and `just copy-setup` can run in a fresh copy.
11. The dev-only sign-in route, from `scaffold/dev_sign_in_controller.ex` beside this file, with its routes in the router's `scope "/dev"`:

        post "/sign-up", <App>Web.DevSignInController, :register
        get "/sign-in/:token", <App>Web.DevSignInController, :show
        live "/signed-in", <App>Web.DevSignedInLive

    It needs `define :get_user_by_email` on the accounts domain and `dev_routes: true` in `config/test.exs`. The design pass's screenshots sign in through it (`skills/design/sign_in_path.exs` in this plugin).

Then `just certify "$(mktemp -d)"` and `just ci` must both pass before the
first story is handed in.

An app whose multitenancy is by schema (`strategy :context`) also needs its own
`ci` recipe: the shared one runs `mix ecto.migrate`, which runs no tenant
migrations.
