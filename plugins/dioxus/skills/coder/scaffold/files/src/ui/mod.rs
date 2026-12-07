//! The pages: the only module both halves compile. A page reaches the app
//! through a server function, whose body runs on the server.
mod home;
mod session;

use dioxus::prelude::*;

pub use home::*;
pub use session::*;

const TAILWIND_CSS: Asset = asset!("/assets/tailwind.css");

// A module of its own for the one `allow`: the catch-all's address never
// fails to parse, and the derive's code for it trips `unreachable_code`.
#[allow(unreachable_code)]
mod routes {
    use super::*;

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
            #[route("/sign-in/:token")]
            LinkPage { token: String },
            // Pages only a signed-in member sees.
            #[layout(Members)]
                #[route("/password")]
                PasswordPage {},
            #[end_layout]
            // Last: any address no route above names.
            #[route("/:..segments")]
            NotFound { segments: Vec<String> },
    }
}
pub use routes::Route;

#[component]
pub fn App() -> Element {
    // Says the page has woken up in the browser, for a walk to wait on
    // before it uses what only the browser does.
    use_effect(|| {
        document::eval("document.documentElement.dataset.awake = 'true'");
    });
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
        main { class: "mx-auto max-w-2xl p-6",
            NoticeBar {}
            Outlet::<Route> {}
        }
    }
}

/// What an address with no page shows, answered as a 404.
#[component]
fn NotFound(segments: Vec<String>) -> Element {
    #[cfg(feature = "server")]
    dioxus::fullstack::FullstackContext::commit_http_status(StatusCode::NOT_FOUND, None);
    rsx! {
        h1 { class: "text-2xl font-bold", "Page not found" }
        p { "There is no page at /{segments.join(\"/\")}." }
        Link { class: "link", to: Route::Home {}, "Back to the start" }
    }
}
