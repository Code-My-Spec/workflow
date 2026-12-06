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
    let fields = [("name", "A Member"), ("email", "new@example.com")];
    let told = submits(&browser, "/api/sign_up", &fields).await;
    assert!(
        told.contains("We mailed a sign-in link to new@example.com."),
        "{told}"
    );
    assert!(page(&browser, "/").await.contains("Not signed in"));

    let link = mailed_link("new@example.com");
    let asks = page(&browser, &link).await;
    assert!(asks.contains("Sign in as new@example.com"), "{asks}");

    let token = link.trim_start_matches("/sign-in/");
    let home = submits(&browser, "/api/use_link", &[("token", token)]).await;
    assert!(home.contains("Signed in as new@example.com"), "{home}");
    assert!(home.contains("Signed in."), "{home}");
    // The notice shows once.
    assert!(!page(&browser, "/").await.contains("Signed in.</div>"));

    // A used link signs nobody in, on any browser.
    let other = browse(&db).await;
    assert!(page(&other, &link).await.contains("invalid or has expired"));
    let refused = submits(&other, "/api/use_link", &[("token", token)]).await;
    assert!(refused.contains("invalid or has expired"), "{refused}");
    assert!(page(&other, "/").await.contains("Not signed in"));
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

    let short = submits(&browser, "/api/set_password", &[("password", "short")]).await;
    assert!(short.contains("at least 8 characters"), "{short}");
    let set = submits(
        &browser,
        "/api/set_password",
        &[("password", "a-long-password")],
    )
    .await;
    assert!(set.contains("Your password is set."), "{set}");

    let out = submits(&browser, "/api/sign_out", &[]).await;
    assert!(out.contains("Signed out."), "{out}");
    assert!(out.contains("Not signed in"), "{out}");

    let wrong = [
        ("email", "member@example.com"),
        ("password", "wrong-password"),
    ];
    let refused = submits(&browser, "/api/sign_in", &wrong).await;
    assert!(refused.contains("do not match"), "{refused}");

    let right = [
        ("email", "member@example.com"),
        ("password", "a-long-password"),
    ];
    let home = submits(&browser, "/api/sign_in", &right).await;
    assert!(home.contains("Signed in as member@example.com"), "{home}");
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
}
