use dioxus::prelude::*;
use serde::{Deserialize, Serialize};

use super::{sign_out, Route};

/// What the home page shows.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct HomeData {
    pub members: i64,
    pub signed_in_as: Option<String>,
}

#[get("/api/home", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn home_data() -> Result<HomeData, ServerFnError> {
    use crate::server::{session, users};
    Ok(HomeData {
        members: users::count(&db).await?,
        signed_in_as: session::member(&db, &session)
            .await?
            .map(|member| member.email),
    })
}

#[component]
pub fn Home() -> Element {
    // Loaded on the server, so it is in the HTML the server sends.
    let mut home = use_loader(home_data)?;
    let mut count = use_signal(|| 0);
    let mut leave = use_action(sign_out);
    let data = home.read().clone();

    rsx! {
        h1 { class: "text-3xl font-bold", "__title__" }
        p { id: "members", "{data.members} members" }
        if let Some(email) = data.signed_in_as {
            p { id: "member", "Signed in as {email}" }
            div {
                button {
                    id: "sign-out",
                    class: "btn",
                    onclick: move |_| async move {
                        leave.call().await;
                        home.restart();
                    },
                    "Sign out"
                }
            }
        } else {
            p { id: "member", "Not signed in" }
            div { class: "flex gap-2",
                Link { class: "btn btn-primary", to: Route::SignUpPage {}, "Sign up" }
                Link { class: "btn", to: Route::SignInPage {}, "Sign in" }
            }
        }
        // Only the browser does this: it shows the page woke up.
        div {
            button { id: "counter", class: "btn btn-outline mt-6", onclick: move |_| count += 1,
                "Clicked {count} times"
            }
        }
    }
}
