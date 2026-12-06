use dioxus::{fullstack::Form, prelude::*};
use serde::{Deserialize, Serialize};

use super::{refusal, Route};

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SignUp {
    pub name: String,
    pub email: String,
    pub password: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SignIn {
    pub email: String,
    pub password: String,
}

#[post("/api/sign_up", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn sign_up(form: Form<SignUp>) -> Result<(), ServerFnError> {
    use crate::server::{session as browser, users};
    let Form(SignUp {
        name,
        email,
        password,
    }) = form;
    let member = users::register(&db, &name, &email, &password).await?;
    Ok(browser::sign_in(&session, &member).await?)
}

#[post("/api/sign_in", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn sign_in(form: Form<SignIn>) -> Result<(), ServerFnError> {
    use crate::server::{session as browser, users};
    let member = users::authenticate(&db, &form.0.email, &form.0.password).await?;
    Ok(browser::sign_in(&session, &member).await?)
}

#[post("/api/sign_out", session: tower_sessions::Session)]
pub async fn sign_out() -> Result<(), ServerFnError> {
    Ok(crate::server::session::sign_out(&session).await?)
}

#[component]
pub fn SignUpPage() -> Element {
    let mut action = use_action(sign_up);
    let nav = use_navigator();

    rsx! {
        h1 { class: "text-2xl font-bold", "Sign up" }
        form {
            class: "flex flex-col gap-3 mt-4",
            onsubmit: move |event: FormEvent| async move {
                event.prevent_default();
                if let Ok(values) = event.parsed_values::<SignUp>() {
                    action.call(Form(values)).await;
                    if matches!(action.value(), Some(Ok(_))) {
                        nav.push(Route::Home {});
                    }
                }
            },
            input { class: "input", r#type: "text", name: "name", placeholder: "Name" }
            input { class: "input", r#type: "email", name: "email", placeholder: "Email" }
            input { class: "input", r#type: "password", name: "password", placeholder: "Password" }
            button { class: "btn btn-primary", r#type: "submit", "Sign up" }
        }
        if let Some(Err(error)) = action.value() {
            p { class: "text-error mt-2", "{refusal(&error)}" }
        }
    }
}

#[component]
pub fn SignInPage() -> Element {
    let mut action = use_action(sign_in);
    let nav = use_navigator();

    rsx! {
        h1 { class: "text-2xl font-bold", "Sign in" }
        form {
            class: "flex flex-col gap-3 mt-4",
            onsubmit: move |event: FormEvent| async move {
                event.prevent_default();
                if let Ok(values) = event.parsed_values::<SignIn>() {
                    action.call(Form(values)).await;
                    if matches!(action.value(), Some(Ok(_))) {
                        nav.push(Route::Home {});
                    }
                }
            },
            input { class: "input", r#type: "email", name: "email", placeholder: "Email" }
            input { class: "input", r#type: "password", name: "password", placeholder: "Password" }
            button { class: "btn btn-primary", r#type: "submit", "Sign in" }
        }
        if let Some(Err(error)) = action.value() {
            p { class: "text-error mt-2", "{refusal(&error)}" }
        }
    }
}
