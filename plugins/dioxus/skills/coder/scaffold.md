# Starting a full-stack Dioxus project

For a project with an empty repository. A project CodeMySpec hosts already
has this app in its repository from the moment it was created: go to step 3.
Otherwise run at the repository's root.

1. The tools, once per machine: the stable Rust toolchain with the browser's
   target, and the commands the recipes call.

       rustup target add wasm32-unknown-unknown
       cargo install --locked cargo-binstall
       cargo binstall --no-confirm --locked cargo-nextest clippy-sarif

   `dx`, which builds both halves, is not one of them: each project names
   its version in its `justfile`, and `just copy-setup` installs that one
   under `~/.cargo/dx/<version>`, beside any other project's.

   Also `just`, `psql` and a Postgres that answers at
   `postgres://postgres:postgres@localhost:5432` (or the address in
   `POSTGRES_URL`).

2. The app: `scaffold/new <app_name>`, beside this file, with the crate's name
   in snake_case. It needs nothing but Python 3, and writes:

   - One crate for both halves: `src/ui/` (pages and server functions) and
     `src/server/` (rules and data, with sqlx on Postgres).
   - Members, with cookie sessions kept in the database, and sign-up, sign-in
     and sign-out.
   - Tailwind with daisyUI, built with no Node.
   - A database per copy, and one per test.
   - `tests/common/`, the helpers every story's test starts from, and
     `tests/stories/` for them.
   - The `justfile` the loop and CI call.
   - `browser/`, where journeys are walked in a real browser by Playwright.
     This is the one thing that needs Node on the machine: `just run` installs
     Playwright and its browser there the first time, and `just demo` takes
     each journey stage's screenshot from the same walk.
   - The structure file (`.code_my_spec/architecture/structure.json`): one
     module, `app`, with `server` and `ui` nested in it, each allowed the
     other (the server renders the pages, and the pages call the server).
     The architect changes it as the app grows; `just static` holds the code
     to it.
   - What CodeMySpec's hosting runs: `/health`, `bin/server` and
     `bin/migrate`, the `Dockerfile`, Kamal's config for dev, uat and prod,
     and the four workflow callers.

3. Check it, then commit everything, `assets/tailwind.css` included:

       just copy-setup
       just build
       just run "$(mktemp -d)"
       just certify "$(mktemp -d)"

   `just server` runs it at http://localhost:8080.

A deploy needs nothing more: the app takes its database from `DATABASE_URL`
and its port from `PORT`, which CodeMySpec's hosting gives every environment.

The first build of a new checkout takes a few minutes and several gigabytes
under `target/`. A work copy starts from the main checkout's build
(`just copy-setup`), so build the main checkout once after cloning.
