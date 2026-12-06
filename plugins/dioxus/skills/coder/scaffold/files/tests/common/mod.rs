//! What every story's and journey's test starts from. The reviewer is shown
//! every change here.
#![allow(dead_code)]

pub use axum_test::TestServer;
pub use sqlx::PgPool;

use __app__::server::{self, mail, users};

/// The app on this test's own database, seen as a browser sees it: cookies
/// are kept from one request to the next. `db` is what `#[sqlx::test]` gives
/// the test, already migrated.
///
/// The app is kept for the life of the test's process, past the browser: its
/// server functions run on threads of the app's own, and a connection opened
/// there stops working when they stop, so `db` would fail once a browser was
/// dropped.
pub async fn browse(db: &PgPool) -> TestServer {
    static APPS: std::sync::Mutex<Vec<axum::Router>> = std::sync::Mutex::new(Vec::new());
    let router = server::router(db.clone()).await.expect("the app");
    APPS.lock().expect("the apps").push(router.clone());
    TestServer::builder().save_cookies().build(router)
}

/// The page at `path`, as HTML.
pub async fn page(browser: &TestServer, path: &str) -> String {
    let html = browser.get(path).await.text();
    slide(&html);
    html
}

/// While a demo is made (`SLIDES_DIR` set), keeps the last page a test saw,
/// as `<test's name>.html`: `just demo` turns each journey stage's into a
/// screenshot.
fn slide(html: &str) {
    let Ok(dir) = std::env::var("SLIDES_DIR") else {
        return;
    };
    let test = std::thread::current()
        .name()
        .unwrap_or("test")
        .replace("::", ".");
    std::fs::write(format!("{dir}/{test}.html"), html).expect("the slide");
}

/// Sends a page's form the way the page does: `action` is the address of the
/// form's server function (`/api/<name>`), `fields` its inputs by name. The
/// answer is the page the form leads to, which shows the form's notice or
/// the words of its refusal.
pub async fn submits(browser: &TestServer, action: &str, fields: &[(&str, &str)]) -> String {
    let answer = browser.post(action).form(fields).await;
    match answer.maybe_header("location") {
        Some(to) => page(browser, to.to_str().expect("an address")).await,
        None => answer.text(),
    }
}

/// The address a mailed sign-in link leads to (`/sign-in/<token>`), from the
/// newest mail to `email`.
pub fn mailed_link(email: &str) -> String {
    let mails = mail_to(email);
    let body = &mails.last().expect("a mail").body;
    let from = body.find("/sign-in/").expect("a sign-in link");
    body[from..]
        .split_whitespace()
        .next()
        .expect("a link")
        .to_string()
}

/// Signs this browser in as `email` by a mailed link, as the link's page does.
pub async fn signed_in_by_link(browser: &TestServer, email: &str) {
    submits(browser, "/api/request_link", &[("email", email)]).await;
    let link = mailed_link(email);
    let token = link.trim_start_matches("/sign-in/");
    submits(browser, "/api/use_link", &[("token", token)]).await;
}

/// A member who has signed up through the sign-up form and signed in by the
/// link it mailed.
pub async fn signed_up(browser: &TestServer, email: &str) {
    submits(
        browser,
        "/api/sign_up",
        &[("name", "A Member"), ("email", email)],
    )
    .await;
    let link = mailed_link(email);
    let token = link.trim_start_matches("/sign-in/");
    submits(browser, "/api/use_link", &[("token", token)]).await;
}

/// A member who exists but is not signed in on this browser.
pub async fn member(db: &PgPool, email: &str) -> users::User {
    users::register(db, "A Member", email)
        .await
        .expect("a member")
}

/// The mail the app has sent `email`, oldest first: what it would have sent
/// by SMTP is kept instead while testing.
pub fn mail_to(email: &str) -> Vec<mail::Mail> {
    mail::outbox(email)
}
