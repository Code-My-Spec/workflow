use dioxus::{
    fullstack::{Form, Redirect},
    prelude::*,
};
use serde::{Deserialize, Serialize};

use super::Route;

/// One notice for the page, left by the form that led here.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Notice {
    pub refusal: bool,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SignUp {
    pub name: String,
    pub email: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LinkRequest {
    pub email: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Link {
    pub token: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SignIn {
    pub email: String,
    pub password: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct NewPassword {
    pub password: String,
}

/// What both forms that mail a link say, whether or not the email is a
/// member's: the page never says which emails are.
#[cfg(feature = "server")]
const MAILED: &str = "If that email is a member's, a sign-in link is on its way.";

/// The notice left for this page. Reading it takes it: it shows once.
#[get("/api/notice", session: tower_sessions::Session)]
pub async fn notice() -> Result<Option<Notice>, ServerFnError> {
    let flash = crate::server::session::take_flash(&session).await?;
    Ok(flash.map(|flash| Notice {
        refusal: flash.refusal,
        text: flash.text,
    }))
}

/// Adds the member and mails their first sign-in link.
#[post("/api/sign_up", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn sign_up(form: Form<SignUp>) -> Result<Redirect, ServerFnError> {
    use crate::server::{forms, login_links, users};
    let did = async {
        let member = users::register(&db, &form.0.name, &form.0.email).await?;
        login_links::send(&db, &member).await?;
        Ok(format!("We mailed a sign-in link to {}.", member.email))
    };
    Ok(forms::answered(&session, "/sign-up", "/sign-in", did.await).await)
}

/// Mails a sign-in link to the member with this email.
#[post("/api/request_link", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn request_link(form: Form<LinkRequest>) -> Result<Redirect, ServerFnError> {
    use crate::server::{forms, login_links};
    let did = async {
        login_links::request(&db, &form.0.email).await?;
        Ok(MAILED.to_string())
    };
    Ok(forms::answered(&session, "/sign-in", "/sign-in", did.await).await)
}

/// The email of the member a mailed link signs in, while the link can be used.
#[get("/api/link_owner/:token", db: axum::Extension<sqlx::PgPool>)]
pub async fn link_owner(token: String) -> Result<Option<String>, ServerFnError> {
    let owner = crate::server::login_links::owner(&db, &token).await?;
    Ok(owner.map(|member| member.email))
}

/// Signs in with a mailed link, which is then used up.
#[post("/api/use_link", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn use_link(form: Form<Link>) -> Result<Redirect, ServerFnError> {
    use crate::server::{forms, login_links, session as browser};
    let did = async {
        let member = login_links::redeem(&db, &form.0.token).await?;
        browser::sign_in(&session, &member).await?;
        Ok("Signed in.".to_string())
    };
    Ok(forms::answered(&session, "/sign-in", "/", did.await).await)
}

/// Signs in a member who has chosen a password.
#[post("/api/sign_in", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn sign_in(form: Form<SignIn>) -> Result<Redirect, ServerFnError> {
    use crate::server::{forms, session as browser, users};
    let did = async {
        let member = users::authenticate(&db, &form.0.email, &form.0.password).await?;
        browser::sign_in(&session, &member).await?;
        Ok("Signed in.".to_string())
    };
    Ok(forms::answered(&session, "/sign-in", "/", did.await).await)
}

/// Gives the signed-in member a password to sign in with.
#[post("/api/set_password", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn set_password(form: Form<NewPassword>) -> Result<Redirect, ServerFnError> {
    use crate::server::{forms, session as browser, users};
    let did = async {
        let member = browser::signed_in(&db, &session).await?;
        users::set_password(&db, &member, &form.0.password).await?;
        Ok("Your password is set.".to_string())
    };
    Ok(forms::answered(&session, "/password", "/", did.await).await)
}

#[post("/api/sign_out", session: tower_sessions::Session)]
pub async fn sign_out() -> Result<Redirect, ServerFnError> {
    use crate::server::{forms, session as browser};
    let did = async {
        browser::sign_out(&session).await?;
        Ok("Signed out.".to_string())
    };
    Ok(forms::answered(&session, "/", "/", did.await).await)
}

/// The signed-in member's email, or none.
#[get("/api/member", db: axum::Extension<sqlx::PgPool>, session: tower_sessions::Session)]
pub async fn member() -> Result<Option<String>, ServerFnError> {
    use crate::server::session as browser;
    Ok(browser::member(&db, &session).await?.map(|m| m.email))
}

/// The layout of the pages only a member sees: `#[layout(Members)]` in
/// `Route`. Someone signed out is sent to sign in.
#[component]
pub fn Members() -> Element {
    let member = use_loader(member)?;
    if member.read().is_some() {
        return rsx! { Outlet::<Route> {} };
    }
    #[cfg(feature = "server")]
    if let Some(page) = dioxus::fullstack::FullstackContext::current() {
        use dioxus::fullstack::{HeaderValue, StatusCode};
        page.add_response_header(
            dioxus::fullstack::http::header::LOCATION,
            HeaderValue::from_static("/sign-in"),
        );
        dioxus::fullstack::FullstackContext::commit_http_status(StatusCode::SEE_OTHER, None);
    }
    rsx! {
        p { "Sign in to see this page." }
        Link { class: "btn btn-primary mt-4", to: Route::SignInPage {}, "Sign in" }
    }
}

/// The notice a form left for this page, above the page's own content.
#[component]
pub fn NoticeBar() -> Element {
    let notice = use_loader(notice)?;
    let shown = notice.read().clone();
    rsx! {
        if let Some(notice) = shown {
            div {
                id: "notice",
                role: "status",
                class: if notice.refusal { "alert alert-error mb-4" } else { "alert alert-info mb-4" },
                "{notice.text}"
            }
        }
    }
}

#[component]
pub fn SignUpPage() -> Element {
    rsx! {
        h1 { class: "text-2xl font-bold", "Sign up" }
        form { class: "flex flex-col gap-3 mt-4", method: "post", action: "/api/sign_up",
            input { class: "input", r#type: "text", name: "name", placeholder: "Name", required: true }
            input { class: "input", r#type: "email", name: "email", placeholder: "Email", required: true }
            button { class: "btn btn-primary", r#type: "submit", "Sign up" }
        }
        p { class: "mt-4 text-sm", "We mail you a link to sign in with. No password is needed." }
    }
}

#[component]
pub fn SignInPage() -> Element {
    rsx! {
        h1 { class: "text-2xl font-bold", "Sign in" }
        form { class: "flex flex-col gap-3 mt-4", method: "post", action: "/api/request_link",
            input { class: "input", r#type: "email", name: "email", placeholder: "Email", required: true }
            button { class: "btn btn-primary", r#type: "submit", "Mail me a sign-in link" }
        }
        h2 { class: "text-lg font-bold mt-8", "Or with your password" }
        form { class: "flex flex-col gap-3 mt-4", method: "post", action: "/api/sign_in",
            input { class: "input", r#type: "email", name: "email", placeholder: "Email", required: true }
            input { class: "input", r#type: "password", name: "password", placeholder: "Password", required: true }
            button { class: "btn", r#type: "submit", "Sign in" }
        }
    }
}

/// Where a mailed link leads. The link is used only when the button is
/// pressed, so a mail scanner that opens it does not use it up.
#[component]
pub fn LinkPage(token: String) -> Element {
    let owner = use_loader({
        let token = token.clone();
        move || link_owner(token.clone())
    })?;
    let email = owner.read().clone();
    rsx! {
        h1 { class: "text-2xl font-bold", "Sign in" }
        if let Some(email) = email {
            form { class: "flex flex-col gap-3 mt-4", method: "post", action: "/api/use_link",
                input { r#type: "hidden", name: "token", value: "{token}" }
                button { class: "btn btn-primary", r#type: "submit", "Sign in as {email}" }
            }
        } else {
            p { class: "mt-4", "That sign-in link is invalid or has expired." }
            Link { class: "link", to: Route::SignInPage {}, "Ask for a new one" }
        }
    }
}

#[component]
pub fn PasswordPage() -> Element {
    rsx! {
        h1 { class: "text-2xl font-bold", "Choose a password" }
        p { class: "mt-2 text-sm", "Optional: a mailed link always signs you in." }
        form { class: "flex flex-col gap-3 mt-4", method: "post", action: "/api/set_password",
            input {
                class: "input",
                r#type: "password",
                name: "password",
                placeholder: "Password",
                minlength: 8,
                required: true,
            }
            button { class: "btn btn-primary", r#type: "submit", "Set password" }
        }
    }
}
