//! What every story's and journey's test starts from. The reviewer is shown
//! every change here.
#![allow(dead_code)]

pub use axum_test::TestServer;
pub use sqlx::PgPool;

use __app__::server::{self, users};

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
/// answer's text holds the words of a refusal.
pub async fn submits(browser: &TestServer, action: &str, fields: &[(&str, &str)]) -> String {
    browser.post(action).form(fields).await.text()
}

/// A member who has signed up through the sign-up form, and is signed in.
pub async fn signed_up(browser: &TestServer, email: &str) {
    let fields = [
        ("name", "A Member"),
        ("email", email),
        ("password", "a-long-password"),
    ];
    submits(browser, "/api/sign_up", &fields).await;
}

/// A member who exists but is not signed in on this browser.
pub async fn member(db: &PgPool, email: &str) -> users::User {
    users::register(db, "A Member", email, "a-long-password")
        .await
        .expect("a member")
}
