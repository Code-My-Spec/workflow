---
name: dioxus-coder
description: Gives the coder and the reviewer the rules for a full-stack Dioxus project: the two halves of the crate, pages and components, server functions, forms, routes, where rules and data live, migrations, the signed-in member, Tailwind and daisyUI. Read it before writing or reviewing a page, a server function, a rule, a query or a migration.
---

# Dioxus, for the coder

The app is one crate compiled twice: for the server (feature `server`) and for
the browser as wasm (feature `web`). The server renders a page to HTML with
its data in it, then the same code wakes it up in the browser.

- Run tests with `just run "$(mktemp -d)" <filter>` and the checks (format, clippy, structure, the enforcer) with `just certify "$(mktemp -d)"`, never a bare `cargo nextest run` or `cargo test`: the recipes name this copy's database, the `server` feature and cargo's place on the PATH. For any other cargo command, `export PATH="$HOME/.cargo/bin:$PATH"` first if cargo is not found.
- Check both halves while you write: `cargo check --features server --tests`, then `cargo check --lib --bins --target wasm32-unknown-unknown --features web`. Never build with `--all-features`.
- Write Dioxus 0.8 (`dioxus.md`). What you remember is likely an older version: there is no `cx`, no `Scope`, no `use_state`, no `#[server]` with `ServerFnError::new` everywhere.

## Where things live

- `src/server/` is the server only: the app's rules and data. A record has one module, `src/server/<name>.rs`, with its struct and the functions that read and write it. That module is the app's public API for the record. `src/server/users.rs` is the pattern.
- `src/ui/` is the only module both halves compile: pages, components, server functions and the plain types that cross the wire. Nothing in `src/ui/` outside a server function's body names `crate::server` or a server-only crate, because the browser half does not have them.
- A page reaches the app only through a server function. Its body gets what it needs, calls `src/server/`, and holds no rule of its own.

## Rules and data

- A rule lives in the record's module and refuses with `refuse("the words the person reads")`. A server function passes that on with `?`: the page shows exactly those words.
- Queries are sqlx with SQL you write: `sqlx::query_as("select ... where id = $1").bind(id).fetch_one(db)`, into a struct with `#[derive(sqlx::FromRow)]`. Never the `query!` macros: they need a database at build time, and the image is built without one. Always `bind`, never format a value into SQL.
- A change to the database is a migration: `just migration add_tasks` makes the empty file in `migrations/`, you write its SQL. Never edit a migration that is on main. The app applies them as it starts, and every test starts from all of them.
- Who may do something is checked in the record's function, which takes the member. A server function gets the member with `session::signed_in(&db, &session).await?` (or `session::member` for a page that also serves someone signed out) and passes them in. Members sign in by a mailed link (`src/server/login_links.rs`); a password is theirs to add, so `password_hash` may be none.
- A record that belongs to a member has a `user_id bigint not null references users(id)`, and every read of it filters by that member, in the record's module.
- Mail is `mail::send(to, subject, body).await?`, from a function in `src/server/`. With `RESEND_API_KEY` set it goes out through Resend, from `MAIL_FROM`; with none it is kept, and `/dev/mailbox` shows it while developing (never in a deploy). A link in a mail starts from the address the app is reached at, not `localhost`.
- `src/server/givens.rs` is QA's: where each journey's walk stands after a stage, made by calling your functions. It is in debug builds only. When you change a function's arguments, change its calls there too.
- A form that signs a person in or sends mail to an address they typed is counted: add its `/api/<name>` to `COUNTED` in `src/server/limits.rs`. In a deploy, one address gets ten of those a minute, then 429.
- Every page carries a content security policy (`content_from` in `src/server/mod.rs`): scripts, styles, fonts, images and requests come from this app alone. A page that needs another host (a font, a map, a payment form) fails silently in the browser until you name the host there, in the directive for its kind.
- Say what happened with `tracing::info!` (or `warn!`, `error!`), with fields, not `println!`: it is the log on stdout and, in a deploy, goes to the collector with a trace of every request (`src/server/telemetry.rs`). Every answer carries its request's id as `x-request-id`.
- Settings come from the environment, read in `src/server/mod.rs` only.

## Pages

- A server function is `#[get("/api/<name>", ...)]` for a read and `#[post("/api/<name>", ...)]` for a form, in `src/ui/`. A read returns `Result<T, ServerFnError>`; a form's returns `Result<Redirect, ServerFnError>`. The database and the session are named in the attribute, as `src/ui/session.rs` does. Keep the address `/api/<function name>`: the tests post to it.
- What a server function takes and returns crosses the wire: plain types with `Serialize`, `Deserialize`, `Clone` and `PartialEq`, defined under `src/ui/`. Never a record's struct from `src/server/`.
- A form is plain HTML: `form { method: "post", action: "/api/<name>", ... }`, with no `onsubmit`, so it works before the page has woken up in the browser. Its server function takes `Form<T>`, with one field of `T` per `<input name=...>`, does the work in one `async` block that ends in the notice to show, and answers with `forms::answered(&session, back, on, did.await).await`: done goes on to `on` with the notice, a refusal goes back to `back` (the form's own page) with the refusal's words. The layout's `NoticeBar` shows either, once. `SignUpPage` and `sign_up` in `src/ui/session.rs` are the pattern.
- Data a page shows on load is `use_loader(server_function)?`, so it is in the HTML the server sends. A form's redirect loads the page again, so it shows what the form changed.
- A new page is a variant of `Route` in `src/ui/mod.rs`, and a component of the same name. A page only a signed-in member sees goes under `#[layout(Members)]` there: someone signed out is sent to `/sign-in`. That is for the page; the rule is still checked in the record's function.
- Keep every `id` and `data-*` a test names. A journey's walk finds things as a person does (a button's words, a field's placeholder) and by `id`: changing either changes a test.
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
pub async fn add_task(form: Form<NewTask>) -> Result<Redirect, ServerFnError> {
    use crate::server::{forms, session as browser, tasks};
    let did = async {
        let member = browser::signed_in(&db, &session).await?;
        tasks::add(&db, &member, &form.0.title).await?;
        Ok("Task added.".to_string())
    };
    Ok(forms::answered(&session, "/tasks", "/tasks", did.await).await)
}

#[component]
pub fn TasksPage() -> Element {
    rsx! {
        form { class: "flex gap-2", method: "post", action: "/api/add_task",
            input { class: "input", r#type: "text", name: "title", placeholder: "Title" }
            button { class: "btn btn-primary", r#type: "submit", "Add" }
        }
    }
}
```

`Form` and `Redirect` are `dioxus::fullstack::{Form, Redirect}`.

## Beside this file

- `dioxus.md`: before writing any Dioxus, for the 0.8 names and the older ones not to write.
- `scaffold.md`: when the project has no app yet, for the one command that starts it and what to check after.

Where the project's files and this one disagree, the project's files win.
