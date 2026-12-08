use crate::common::*;

// In a deploy, one address gets ten tries a minute at the forms that sign a
// person in or mail them; the next is refused, and another address is not.
#[sqlx::test]
async fn an_address_runs_out_of_tries_at_signing_in(db: PgPool) {
    // A test is a process of its own, so this is no other test's setting.
    std::env::set_var("DEPLOY_HOST", "app.example.com");
    let browser = browse(&db).await;
    let fields = [("email", "member@example.com"), ("password", "a guess")];
    let tries = |from: &'static str| {
        browser
            .post("/api/sign_in")
            .add_header("x-forwarded-for", from)
            .form(&fields)
    };

    for _ in 0..10 {
        assert_ne!(tries("203.0.113.9").await.status_code(), 429);
    }
    let refused = tries("203.0.113.9").await;
    assert_eq!(refused.status_code(), 429);
    assert_eq!(
        refused.text(),
        "Too many tries. Wait a minute and try again."
    );
    // The proxy writes the address last: what a sender puts first is not it.
    assert_eq!(tries("198.51.100.1, 203.0.113.9").await.status_code(), 429);
    assert_ne!(tries("198.51.100.1").await.status_code(), 429);
}

// A member with five links waiting is mailed no sixth, and told the same.
#[sqlx::test]
async fn asking_for_link_after_link_stops_mailing(db: PgPool) {
    let browser = browse(&db).await;
    member(&db, "member@example.com").await;
    for _ in 0..6 {
        let page = visit(&browser, "/sign-in")
            .await
            .fill_in("Email", "member@example.com")
            .click_button("Mail me a sign-in link")
            .await;
        page.assert_has("#notice", "sign-in link");
    }
    assert_eq!(mail_to("member@example.com").len(), 5);
}
