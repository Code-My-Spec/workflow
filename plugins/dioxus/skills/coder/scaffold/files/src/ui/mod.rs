//! The pages: the only module both halves compile. A page reaches the app
//! through a server function, whose body runs on the server.
mod home;
mod session;

use dioxus::prelude::*;

pub use home::*;
pub use session::*;

const TAILWIND_CSS: Asset = asset!("/assets/tailwind.css");

#[derive(Debug, Clone, Routable, PartialEq)]
#[rustfmt::skip]
pub enum Route {
    #[layout(Layout)]
        #[route("/")]
        Home {},
        #[route("/sign-up")]
        SignUpPage {},
        #[route("/sign-in")]
        SignInPage {},
}

#[component]
pub fn App() -> Element {
    rsx! {
        document::Title { "__title__" }
        document::Link { rel: "stylesheet", href: TAILWIND_CSS }
        Router::<Route> {}
    }
}

#[component]
fn Layout() -> Element {
    rsx! {
        div { class: "navbar bg-base-200",
            Link { class: "btn btn-ghost text-xl", to: Route::Home {}, "__title__" }
        }
        main { class: "mx-auto max-w-2xl p-6", Outlet::<Route> {} }
    }
}

/// The words of a refusal, for a page to show under its form.
pub fn refusal(error: &dioxus::CapturedError) -> String {
    match error.downcast_ref::<ServerFnError>() {
        Some(ServerFnError::ServerError { message, .. }) => message.clone(),
        _ => "something went wrong".to_string(),
    }
}
