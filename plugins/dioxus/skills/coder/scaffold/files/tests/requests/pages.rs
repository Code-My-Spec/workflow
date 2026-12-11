use crate::common::*;

// The home page is rendered on the server with what the database holds.
#[sqlx::test]
async fn home_shows_the_member_count(db: PgPool) {
    let browser = browse(&db).await;
    let body = page(&browser, "/").await;
    assert!(body.contains("__title__</h1>"), "{body}");
    assert!(body.contains("0 members"), "{body}");
}

// Signing up mails a link; the link's page signs the member in, once.
#[sqlx::test]
async fn signing_up_mails_a_link_that_signs_in_once(db: PgPool) {
    let browser = browse(&db).await;
    visit(&browser, "/")
        .await
        .assert_has("#member", "Not signed in")
        .click_link("Sign up")
        .await
        .fill_in("Name", "A Member")
        .fill_in("Email", "new@example.com")
        .click_button("Sign up")
        .await
        .assert_has("#notice", "We mailed a sign-in link to new@example.com.");
    visit(&browser, "/")
        .await
        .assert_has("#member", "Not signed in");

    let link = mailed_link("new@example.com");
    let home = visit(&browser, &link)
        .await
        .click_button("Sign in as new@example.com")
        .await
        .assert_has("#notice", "Signed in.")
        .assert_has("#member", "Signed in as new@example.com");
    assert_eq!(home.path, "/");
    // The notice shows once.
    visit(&browser, "/")
        .await
        .refute_has("#notice", "Signed in.");

    // A used link signs nobody in, on any browser.
    let other = browse(&db).await;
    visit(&other, &link)
        .await
        .assert_has("main", "invalid or has expired")
        .click_link("Ask for a new one")
        .await
        .assert_has("h1", "Sign in");
    let token = link.trim_start_matches("/sign-in/");
    let refused = submits(&other, "/api/use_link", &[("token", token)]).await;
    assert!(refused.contains("invalid or has expired"), "{refused}");
}

// Asking for a link says the same for a member's email and anyone else's,
// and mails only the member.
#[sqlx::test]
async fn asking_for_a_link_does_not_say_who_is_a_member(db: PgPool) {
    let browser = browse(&db).await;
    member(&db, "member@example.com").await;

    let known = submits(
        &browser,
        "/api/request_link",
        &[("email", "member@example.com")],
    )
    .await;
    let unknown = submits(
        &browser,
        "/api/request_link",
        &[("email", "nobody@example.com")],
    )
    .await;
    assert!(known.contains("a sign-in link is on its way"), "{known}");
    assert!(
        unknown.contains("a sign-in link is on its way"),
        "{unknown}"
    );
    assert_eq!(mail_to("member@example.com").len(), 1);
    assert!(mail_to("nobody@example.com").is_empty());
}

// A password is the member's choice: none works until they set one.
#[sqlx::test]
async fn a_member_who_chose_a_password_signs_in_with_it(db: PgPool) {
    let browser = browse(&db).await;
    signed_up(&browser, "member@example.com").await;

    visit(&browser, "/")
        .await
        .click_link("Choose a password")
        .await
        .fill_in("Password", "short")
        .click_button("Set password")
        .await
        .assert_has("#notice", "at least 8 characters")
        .fill_in("Password", "a-long-password")
        .click_button("Set password")
        .await
        .assert_has("#notice", "Your password is set.");

    visit(&browser, "/")
        .await
        .click_button("Sign out")
        .await
        .assert_has("#notice", "Signed out.")
        .assert_has("#member", "Not signed in")
        .click_link("Sign in")
        .await
        .fill_in("Email", "member@example.com")
        .fill_in("Password", "wrong-password")
        .click_button("Sign in")
        .await
        .assert_has("#notice", "do not match")
        .fill_in("Email", "member@example.com")
        .fill_in("Password", "a-long-password")
        .click_button("Sign in")
        .await
        .assert_has("#member", "Signed in as member@example.com");
}

// A member with no password cannot be signed in with one.
#[sqlx::test]
async fn no_password_signs_in_a_member_who_has_none(db: PgPool) {
    let browser = browse(&db).await;
    member(&db, "member@example.com").await;
    let tried = [("email", "member@example.com"), ("password", "")];
    let refused = submits(&browser, "/api/sign_in", &tried).await;
    assert!(refused.contains("do not match"), "{refused}");
    assert!(page(&browser, "/").await.contains("Not signed in"));
}

// Only a signed-in member sets a password.
#[sqlx::test]
async fn setting_a_password_needs_a_member(db: PgPool) {
    let browser = browse(&db).await;
    let refused = submits(
        &browser,
        "/api/set_password",
        &[("password", "a-long-password")],
    )
    .await;
    assert!(refused.contains("sign in first"), "{refused}");
}

// An address with no page answers 404, with words a person can read.
#[sqlx::test]
async fn an_address_with_no_page_is_a_404(db: PgPool) {
    let browser = browse(&db).await;
    let res = browser.get("/no/such/page").await;
    assert_eq!(res.status_code(), 404);
    assert!(res.text().contains("Page not found"));
}

// A form another site's page sends is refused before the app sees it; the
// app's own page's form is not.
#[sqlx::test]
async fn a_form_sent_from_another_site_is_refused(db: PgPool) {
    let browser = browse(&db).await;
    let fields = [("name", "A Member"), ("email", "member@example.com")];
    let res = browser
        .post("/api/sign_up")
        .add_header("sec-fetch-site", "cross-site")
        .form(&fields)
        .await;
    assert_eq!(res.status_code(), 403);
    assert!(page(&browser, "/").await.contains("0 members"));

    let res = browser
        .post("/api/sign_up")
        .add_header("sec-fetch-site", "same-origin")
        .form(&fields)
        .await;
    assert_eq!(res.status_code(), 303);
    assert!(page(&browser, "/").await.contains("1 members"));
}

// A page for members sends someone signed out to sign in.
#[sqlx::test]
async fn a_members_page_sends_someone_signed_out_to_sign_in(db: PgPool) {
    let browser = browse(&db).await;
    let res = browser.get("/password").await;
    assert_eq!(res.status_code(), 303);
    assert_eq!(res.header("location"), "/sign-in");

    signed_up(&browser, "member@example.com").await;
    assert!(page(&browser, "/password")
        .await
        .contains("Choose a password"));
}

// Every answer carries the headers that keep the app out of other sites'
// frames and its content read as what it is.
#[sqlx::test]
async fn every_answer_carries_the_safety_headers(db: PgPool) {
    let browser = browse(&db).await;
    let res = browser.get("/").await;
    assert_eq!(res.header("x-content-type-options"), "nosniff");
    assert_eq!(res.header("x-frame-options"), "DENY");
    assert_eq!(
        res.header("referrer-policy"),
        "strict-origin-when-cross-origin"
    );
    let policy = res.header("content-security-policy");
    let policy = policy.to_str().expect("a policy");
    for part in [
        "default-src 'self'",
        "frame-ancestors 'none'",
        "form-action 'self'",
    ] {
        assert!(policy.contains(part), "{policy}");
    }
}

// The debug build's devtools socket asks for /_dioxus after every page. It is
// no page: it answers 404 and leaves the notice a form left for the next page.
#[sqlx::test]
async fn the_devtools_socket_does_not_take_a_notice(db: PgPool) {
    let browser = browse(&db).await;
    let answer = browser
        .post("/api/sign_up")
        .form(&[("name", "A Member"), ("email", "new@example.com")])
        .await;
    let to = answer.header("location");
    let to = to.to_str().expect("an address").to_string();

    let socket = browser.get("/_dioxus").expect_failure().await;
    assert_eq!(socket.status_code().as_u16(), 404);

    let body = page(&browser, &to).await;
    assert!(body.contains("We mailed a sign-in link to new@example.com."), "{body}");
}
