---
name: dioxus-coder
description: Gives the coder and the reviewer the rules for a full-stack Dioxus project: the two halves of the crate, pages and components, server functions, forms, routes, where rules and data live, migrations, the signed-in member, Tailwind and daisyUI. Read it before writing or reviewing a page, a server function, a rule, a query or a migration.
---

# Dioxus, for the coder

The app is one crate compiled twice: for the server (feature `server`) and for
the browser as wasm (feature `web`). The server renders a page to HTML with
its data in it, then the same code wakes it up in the browser.

- Run tests with `just run "$(mktemp -d)" <filter>` and the checks with `just certify "$(mktemp -d)"`, never a bare `cargo nextest run` or `cargo test`: the recipes name this copy's database, the `server` feature and cargo's place on the PATH. For any other cargo command, `export PATH="$HOME/.cargo/bin:$PATH"` first if cargo is not found.
- Check both halves while you write: `cargo check --features server --tests`, then `cargo check --lib --bins --target wasm32-unknown-unknown --features web`. Never build with `--all-features`.
- Write Dioxus 0.7 (`dioxus.md`). What you remember is likely an older version: there is no `cx`, no `Scope`, no `use_state`, no `#[server]` with `ServerFnError::new` everywhere.

## Where things live

- `src/server/` is the server only: the app's rules and data. A record has one module, `src/server/<name>.rs`, with its struct and the functions that read and write it. That module is the app's public API for the record. `src/server/users.rs` is the pattern.
- `src/ui/` is the only module both halves compile: pages, components, server functions and the plain types that cross the wire. Nothing in `src/ui/` outside a server function's body names `crate::server` or a server-only crate, because the browser half does not have them.
- A page reaches the app only through a server function. Its body gets what it needs, calls `src/server/`, and holds no rule of its own.

## Rules and data

- A rule lives in the record's module and refuses with `refuse("the words the person reads")`. A server function passes that on with `?`: the page shows exactly those words.
- Queries are sqlx with SQL you write: `sqlx::query_as("select ... where id = $1").bind(id).fetch_one(db)`, into a struct with `#[derive(sqlx::FromRow)]`. Never the `query!` macros: they need a database at build time, and the image is built without one. Always `bind`, never format a value into SQL.
- A change to the database is a migration: `just migration add_tasks` makes the empty file in `migrations/`, you write its SQL. Never edit a migration that is on main. The app applies them as it starts, and every test starts from all of them.
- Who may do something is checked in the record's function, which takes the member. A server function gets the member with `session::signed_in(&db, &session).await?` (or `session::member` for a page that also serves someone signed out) and passes them in.
- A record that belongs to a member has a `user_id bigint not null references users(id)`, and every read of it filters by that member, in the record's module.
- Settings come from the environment, read in `src/server/mod.rs` only.

## Pages

- A server function is `#[get("/api/<name>", ...)]` for a read and `#[post("/api/<name>", ...)]` for a change, in `src/ui/`, returning `Result<T, ServerFnError>`. The database and the session are named in the attribute, as `src/ui/session.rs` does. Keep the address `/api/<function name>`: the tests post to it.
- What a server function takes and returns crosses the wire: plain types with `Serialize`, `Deserialize`, `Clone` and `PartialEq`, defined under `src/ui/`. Never a record's struct from `src/server/`.
- A form's server function takes `Form<T>`, with one field of `T` per `<input name=...>`. The page calls it from `onsubmit` through `use_action`, and shows a refusal with `refusal(&error)`. `SignUpPage` in `src/ui/session.rs` is the pattern.
- Data a page shows on load is `use_loader(server_function)?`, so it is in the HTML the server sends. After a change, call `.restart()` on the loader or navigate.
- A new page is a variant of `Route` in `src/ui/mod.rs`, and a component of the same name.
- Keep every `id` and `data-*` a test names.
- Style with daisyUI's components and Tailwind's utilities, written as whole class names in the `rsx!`, because Tailwind finds classes by reading the source. Never build a class name from pieces, and never set a colour, radius, shadow or font in a page. `just build` writes `assets/tailwind.css` from the classes in use: run it after adding a class and commit the file.
- A crate for the server goes in `Cargo.toml` as `optional = true` and in the `server` feature's list. One the browser needs too is not optional, and must build for wasm.

## Example

Criterion: `A task needs a title. Saving a task with no title is refused with
"title is required".`

`migrations/<time>_add_tasks.sql`, from `just migration add_tasks`:

```sql
create table tasks (
    id bigint generated always as identity primary key,
    user_id bigint not null references users(id),
    title text not null
);
```

`src/server/tasks.rs` (and `pub mod tasks;` in `src/server/mod.rs`):

```rust
use sqlx::PgPool;

use super::{refuse, users::User, Result};

#[derive(Debug, Clone, sqlx::FromRow)]
pub struct Task {
    pub id: i64,
    pub title: String,
}

/// Adds a task for this member. A task needs a title.
pub async fn add(db: &PgPool, member: &User, title: &str) -> Result<Task> {
    if title.trim().is_empty() {
        return refuse("title is required");
    }
    Ok(sqlx::query_as("insert into tasks (user_id, title) values ($1, $2) returning id, title")
        .bind(member.id)
        .bind(title.trim())
        .fetch_one(db)
        .await?)
}
```

The page, in `src/ui/tasks.rs`:

```rust
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct NewTask {
    pub title: String,
}

#[post("/api/add_task", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn add_task(form: Form<NewTask>) -> Result<(), ServerFnError> {
    use crate::server::{session as browser, tasks};
    let member = browser::signed_in(&db, &session).await?;
    tasks::add(&db, &member, &form.0.title).await?;
    Ok(())
}
```

## Beside this file

- `dioxus.md`: before writing any Dioxus, for the 0.7 names and the older ones not to write.
- `scaffold.md`: when the project has no app yet, for the one command that starts it and what to check after.

Where the project's files and this one disagree, the project's files win.
