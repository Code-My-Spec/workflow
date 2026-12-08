//! What every story's and journey's test starts from. The reviewer is shown
//! every change here.
#![allow(dead_code)]

mod visit;

pub use axum_test::TestServer;
pub use sqlx::PgPool;
#[allow(unused_imports)]
pub use visit::{visit, Visit};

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

/// The page at `path`, as HTML. `visit` is the same page with a person's
/// hands on it.
pub async fn page(browser: &TestServer, path: &str) -> String {
    browser.get(path).await.text()
}

/// Sends a form's fields straight to its server function's address
/// (`/api/<name>`), past the page: for what no page lets a person send, as an
/// empty field the page requires. For anything a person can do, `visit` the
/// page and `click_button`. The answer is the page the form leads to.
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

/// Signs this browser in as `email` by a mailed link, as a person does: asks
/// for the link on the sign-in page and presses the button on the link's page.
pub async fn signed_in_by_link(browser: &TestServer, email: &str) {
    visit(browser, "/sign-in")
        .await
        .fill_in("Email", email)
        .click_button("Mail me a sign-in link")
        .await;
    visit(browser, &mailed_link(email))
        .await
        .click_button(&format!("Sign in as {email}"))
        .await;
}

/// A member who has signed up on the sign-up page and signed in by the link
/// it mailed.
pub async fn signed_up(browser: &TestServer, email: &str) {
    visit(browser, "/sign-up")
        .await
        .fill_in("Name", "A Member")
        .fill_in("Email", email)
        .click_button("Sign up")
        .await;
    visit(browser, &mailed_link(email))
        .await
        .click_button(&format!("Sign in as {email}"))
        .await;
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

/// Walks one stage of `journey` in a real browser
/// (`browser/tests/<journey>.spec.ts`) against this copy's app as `just run`
/// built it, on a database of the walk's own. `stages` is the journey's
/// stages in order up to the one under test: the walk starts from the app's
/// given for the stage before it (`src/server/givens.rs`) and walks the last
/// alone. A journey's stage test is this call alone:
/// `common::walk("first-visit", &["signs-up-by-a-mailed-link"])`.
///
/// `just demo` walks every stage from nothing, with no given: that walk is
/// what shows the pages still lead where the givens start.
pub fn walk(journey: &str, stages: &[&str]) {
    let (stage, before) = stages.split_last().expect("a stage");
    let mut just = std::process::Command::new("just");
    just.args([
        "walk-run",
        // Playwright matches this against each file's whole path, and a
        // checkout's own folder may be named for the journey; the folder
        // and extension pin it to the journey's file alone.
        &format!("tests/{journey}.spec"),
        // The stage's id alone, as the end of the test's name. `just` pastes
        // its arguments into the recipe's shell text, hence the quotes.
        "-g",
        &format!("' {stage}$'"),
    ]);
    if let Some(given) = before.last() {
        just.env("GIVEN", given);
    }
    assert!(
        just.status().expect("just").success(),
        "the walk of {journey} fails at {stage}, started after {:?}",
        before.last()
    );
}
