use crate::common::*;
use __app__::server::mail;

// With no RESEND_API_KEY a mail is kept: a test reads it, and the mailbox page
// shows it while developing.
#[sqlx::test]
async fn a_mail_is_kept_and_shown_in_the_mailbox(db: PgPool) {
    let browser = browse(&db).await;
    mail::send("member@example.com", "Your <link>", "Open /sign-in/abc")
        .await
        .expect("sent");

    let kept = mail_to("member@example.com");
    assert_eq!(kept.len(), 1);
    assert_eq!(kept[0].subject, "Your <link>");
    assert!(kept[0].body.contains("/sign-in/abc"));
    assert!(mail_to("other@example.com").is_empty());

    let mailbox = page(&browser, "/dev/mailbox").await;
    assert!(mailbox.contains("Your &lt;link&gt;"), "{mailbox}");
    assert!(mailbox.contains("member@example.com"), "{mailbox}");
}

// What is not an address is refused, not kept.
#[sqlx::test]
async fn a_mail_to_no_address_is_refused(_db: PgPool) {
    assert!(mail::send("not an address", "Hello", "Hi").await.is_err());
    assert!(mail_to("not an address").is_empty());
}

// Through Resend: the mail is posted to its API as the account's key names,
// and a refusal there is an error with Resend's words.
#[tokio::test]
async fn a_mail_goes_to_resend_with_the_key() {
    use axum::{http::HeaderMap, routing::post, Json, Router};
    use std::sync::{Arc, Mutex};

    let seen = Arc::new(Mutex::new(Vec::new()));
    let kept = seen.clone();
    let resend = Router::new().route(
        "/emails",
        post(
            move |headers: HeaderMap, Json(body): Json<serde_json::Value>| async move {
                let key = headers["authorization"].to_str().unwrap().to_string();
                if key != "Bearer re_good" {
                    return (axum::http::StatusCode::UNAUTHORIZED, "API key is invalid");
                }
                kept.lock().unwrap().push(body);
                (axum::http::StatusCode::OK, "{}")
            },
        ),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let api = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, resend).await.unwrap() });

    let mail = mail::Mail {
        to: "member@example.com".to_string(),
        subject: "Hello".to_string(),
        body: "Hi there".to_string(),
    };
    mail::through_resend(&api, "re_good", &mail)
        .await
        .expect("sent");
    let refused = mail::through_resend(&api, "re_bad", &mail).await;
    assert!(
        format!("{refused:?}").contains("API key is invalid"),
        "{refused:?}"
    );

    let seen = seen.lock().unwrap();
    assert_eq!(seen[0]["to"][0], "member@example.com");
    assert_eq!(seen[0]["subject"], "Hello");
    assert_eq!(seen[0]["text"], "Hi there");
    assert!(seen[0]["from"].as_str().unwrap().contains("no-reply@"));
}
