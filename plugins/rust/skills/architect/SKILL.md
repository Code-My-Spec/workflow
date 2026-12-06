---
name: rust-architect
description: Gives the architect how a Rust project's structure file is written and checked: modules by crate path, and the command that runs the check with rust-analyzer. Read it before writing or changing the structure file of a Rust project.
---

# Rust, for the architect

- Names are `crate_name::module::Item`, the crate's name with underscores. Place code by `namespaces` (`my_app::billing`) and by `paths` (`src/billing/**`) together, and spell exports in full: `my_app::billing::*`.
- The crate root (`src/lib.rs`, `src/main.rs`) needs a module too: one named for the app, with namespace `my_app` and path `src/**`, and the others nested in it by `parent`.
- A full-stack Dioxus app has a cycle it cannot avoid: the server renders the pages, and the pages' server functions call the server. Keep `server` and `ui` as two modules nested in the app's, each allowed the other, with `"acyclic": false`. Inside `server`, modules you split out may not depend on `ui`.
- Code behind a feature (`#[cfg(feature = "server")]`) is judged: the check reads the crate with every feature on.
- `tests/`, `benches/`, `examples/` and `build.rs` are not judged.

## The check

    "$CODEMYSPEC_PLUGIN_CORE/bin/structure" rust

run in the work's directory. It needs `rust-analyzer` (a `rustup` component:
`rust-toolchain.toml` lists it in `components`) and takes about as long as a
build. It prints each violation with its file and line, and exits 1 when
there is one.

`just static`, which certify runs, must run it. In a survey, where the
project's `justfile` has no such step, add to its `static` recipe:

    if [ -f .code_my_spec/architecture/structure.json ]; then "${CODEMYSPEC_PLUGIN:-.}/bin/evidence" stamp structure .code_my_spec/evidence/structure.out -- "${CODEMYSPEC_PLUGIN:-.}/bin/structure" rust --format sarif; fi

and add `"rust-analyzer"` to the components in `rust-toolchain.toml`. Change
nothing else outside `.code_my_spec/`.
