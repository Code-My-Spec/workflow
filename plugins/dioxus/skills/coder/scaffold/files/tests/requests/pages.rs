use crate::common::*;

// The home page is rendered on the server with what the database holds.
#[sqlx::test]
async fn home_shows_the_member_count(db: PgPool) {
    let browser = browse(&db).await;
    let body = page(&browser, "/").await;
    assert!(body.contains("__title__</h1>"), "{body}");
    assert!(body.contains("0 members"), "{body}");
}

// A member signs in through the page's own form, and the home page then
// names them: the session reaches a server function.
#[sqlx::test]
async fn signing_in_names_the_member_on_the_home_page(db: PgPool) {
    let browser = browse(&db).await;
    member(&db, "member@example.com").await;
    assert!(page(&browser, "/").await.contains("Not signed in"));

    let wrong = [("email", "member@example.com"), ("password", "wrong")];
    let refused = submits(&browser, "/api/sign_in", &wrong).await;
    assert!(refused.contains("do not match"), "{refused}");

    let right = [
        ("email", "member@example.com"),
        ("password", "a-long-password"),
    ];
    submits(&browser, "/api/sign_in", &right).await;
    let body = page(&browser, "/").await;
    assert!(body.contains("Signed in as member@example.com"), "{body}");
}

// Signing up signs the member in; signing out ends it.
#[sqlx::test]
async fn signing_up_then_out(db: PgPool) {
    let browser = browse(&db).await;
    signed_up(&browser, "new@example.com").await;
    assert!(page(&browser, "/")
        .await
        .contains("Signed in as new@example.com"));

    submits(&browser, "/api/sign_out", &[]).await;
    assert!(page(&browser, "/").await.contains("Not signed in"));
}
