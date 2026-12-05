# Dioxus 0.7

The project pins Dioxus 0.7. Much of what is written about Dioxus is for 0.4
to 0.6 and does not compile. When unsure of a name, read the crate at the
pinned version (`cargo doc -p dioxus --no-deps`, or the source under
`~/.cargo/registry/src/*/dioxus-*-0.7.*`), not memory.

## What to write

```rust
use dioxus::prelude::*;

#[component]
fn Tasks(heading: String) -> Element {          // props are the arguments: owned, PartialEq + Clone
    let mut count = use_signal(|| 0);           // read: count() or count.read()   write: count.set(1), count += 1, count.write()
    let double = use_memo(move || count() * 2); // re-runs when a signal it reads changes
    let tasks = use_loader(list_tasks)?;        // a server function's answer, in the server's HTML

    rsx! {
        h1 { class: "text-2xl", "{heading}" }   // attributes first, then children
        ul {
            for task in tasks.read().iter() {   // loops and ifs directly in rsx
                li { key: "{task.id}", "{task.title}" }
            }
        }
        if count() > 0 {
            p { "Clicked {count} times, doubled {double}" }
        }
        button { class: "btn", onclick: move |_| count += 1, "Count" }
        Link { to: Route::Home {}, "Home" }
    }
}
```

- A component is a function with `#[component]`, a capitalised name, and `-> Element`.
- Hooks (`use_signal`, `use_memo`, `use_loader`, `use_action`, `use_navigator`) are called at the top of a component, never in a loop, an `if` or a closure.
- Never hold `.read()` or `.write()` across an `.await`: clone the value out first.
- What the browser alone can do (local storage, the window) goes in `use_effect`, which the server never runs. The first render in the browser must match the server's HTML.

## Server functions

```rust
#[get("/api/list_tasks", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn list_tasks() -> Result<Vec<TaskRow>, ServerFnError> { /* runs on the server */ }

#[post("/api/add_task", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn add_task(form: Form<NewTask>) -> Result<(), ServerFnError> { /* runs on the server */ }
```

- The names after the address are axum extractors, there in the body as variables. The function's own arguments are what the caller sends.
- `Form` is `dioxus::fullstack::Form`.
- In the browser, calling the function sends the request. On the server it runs the body.

## Forms and actions

```rust
let mut action = use_action(add_task);
let mut tasks = use_loader(list_tasks)?;
rsx! {
    form {
        onsubmit: move |event: FormEvent| async move {
            event.prevent_default();
            if let Ok(values) = event.parsed_values::<NewTask>() {
                action.call(Form(values)).await;
                tasks.restart();
            }
        },
        input { class: "input", r#type: "text", name: "title" }
        button { class: "btn btn-primary", r#type: "submit", "Add" }
    }
    if let Some(Err(error)) = action.value() {
        p { class: "text-error", "{refusal(&error)}" }
    }
}
```

`action.value()` is `None` before the first call, then `Some(Ok(..))` or
`Some(Err(..))`. `action.pending()` is true while it runs.

## Routes

`Route` in `src/ui/mod.rs` derives `Routable`. A variant is a page:
`#[route("/tasks/:id")] TaskPage { id: i64 }` renders the component
`TaskPage`, which takes `id` as a prop. Go to one with
`Link { to: Route::TaskPage { id } }` or `use_navigator().push(Route::Home {})`.

## Names not to write

| Old | 0.7 |
|---|---|
| `cx`, `Scope`, `cx.render(rsx!(...))` | none: a component returns `rsx! { ... }` |
| `use_state`, `use_ref` | `use_signal` |
| `use_future` for data on load | `use_loader` |
| `#[server]` | `#[get("/api/..")]`, `#[post("/api/..")]` |
| `extract().await` in a server function | name the extractor in the attribute |
| `LaunchBuilder::...fullstack()`, `dioxus_fullstack::prelude` | `dioxus::serve`, `dioxus::prelude` |
| `render! { }` | `rsx! { }` |
