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
4. CodeMySpec's pieces (health route, release scripts, deploy files, workflow callers). The package is not on hex yet, so name a checkout of it, and keep `--only dev,test`, without which its `igniter` dependency clashes with the app's:

       mix igniter.install "code_my_spec_app@path:<checkout>/packages/code_my_spec_app" --only dev,test --yes

   `mix igniter.install` exits 0 when it cannot find a package: check that `lib/<app>/release.ex` was written.
5. Credo, which certify runs: `mix igniter.install credo --only dev,test --yes`.
6. The test support the web qa skill expects: `SpecCase`, `JourneyCase`, the shared steps and givens under `test/support/`, with each given made through a code interface or an `Ash.Generator` (the ash qa skill's `test_data.md`).
7. The `justfile`, importing the shared recipes, with certify extended:

       certify *_loop_dir:
           #!/usr/bin/env bash
           set -euo pipefail
           export EVIDENCE_CORRELATION="${EVIDENCE_CORRELATION:-$(uuidgen | tr 'A-Z' 'a-z')}"
           {{evidence}} run migration-versions -- sh {{migration_versions}}
           MIX_ENV=test {{evidence}} run format -- mix format --check-formatted
           MIX_ENV=test {{evidence}} run compiler -- mix compile --warnings-as-errors
           MIX_ENV=test {{evidence}} run ash-codegen -- mix ash.codegen --check
           MIX_ENV=test {{evidence}} stamp credo .code_my_spec/evidence/credo.out -- mix credo --strict --format sarif

   and `copy-setup` as `mix deps.get` then `MIX_ENV=test mix ash.setup`.
8. A dev-only sign-in route for the design pass and the browser: `POST /dev/sign-up` answering a `sign_in_url`, compiled only in dev and test.

Then `just certify "$(mktemp -d)"` and `just ci` must both pass before the
first story is handed in.
