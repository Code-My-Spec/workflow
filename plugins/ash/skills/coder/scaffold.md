# Starting an Ash project

For a project with an empty repository. Run at the repository's root, in this
order, compiling and committing after each.

1. The app, with Phoenix and Ash:

       mix igniter.new <app> --with phx.new --install ash,ash_phoenix,ash_postgres,ash_authentication,ash_authentication_phoenix

2. A sign-in strategy: `mix ash_authentication.add_strategy magic_link`.
3. The database: `mix ash.setup`.
4. CodeMySpec's pieces (health route, release scripts, deploy files, workflow callers): `mix igniter.install code_my_spec_app`.
5. The test support the web qa skill expects: `SpecCase`, `JourneyCase`, the shared steps and givens under `test/support/`, with each given made through a code interface or an `Ash.Generator` (the ash qa skill's `test_data.md`).
6. The `justfile`, importing the shared recipes, with certify extended:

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
7. A dev-only sign-in route for the design pass and the browser: `POST /dev/sign-up` answering a `sign_in_url`, compiled only in dev and test.

Then `just certify "$(mktemp -d)"` and `just ci` must both pass before the
first story is handed in.
