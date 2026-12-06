//! Mail. With `RESEND_API_KEY` set it goes out through Resend. With none it
//! is kept in the outbox: `/dev/mailbox` shows it while developing, and a
//! test reads it.
use std::sync::Mutex;

use axum::response::Html;

use super::{Error, Result};

/// One plain-text mail.
#[derive(Debug, Clone, PartialEq)]
pub struct Mail {
    pub to: String,
    pub subject: String,
    pub body: String,
}

/// How many mails the outbox keeps: the newest.
const KEPT: usize = 100;

static OUTBOX: Mutex<Vec<Mail>> = Mutex::new(Vec::new());

/// Where Resend takes mail.
const RESEND: &str = "https://api.resend.com";

fn failed(e: impl std::fmt::Display) -> Error {
    Error::Mail(e.to_string())
}

/// Who the app's mail is from: `MAIL_FROM`, else no-reply at the deploy's
/// host. Resend sends only from a domain it has verified.
fn from() -> String {
    std::env::var("MAIL_FROM").unwrap_or_else(|_| {
        let host = std::env::var("DEPLOY_HOST").unwrap_or_else(|_| "localhost".to_string());
        format!("__title__ <no-reply@{host}>")
    })
}

/// Sends one plain-text mail, or keeps it in the outbox with no
/// `RESEND_API_KEY`. What is plainly not an address is refused either way.
pub async fn send(to: &str, subject: &str, body: &str) -> Result<()> {
    let mail = Mail {
        to: to.to_string(),
        subject: subject.to_string(),
        body: body.to_string(),
    };
    if !to.contains('@') || to.contains(char::is_whitespace) {
        return Err(failed(format!("{to:?} is not an address")));
    }

    match std::env::var("RESEND_API_KEY") {
        Ok(key) => through_resend(RESEND, &key, &mail).await,
        Err(_) => {
            dioxus::logger::tracing::info!(
                "no RESEND_API_KEY: mail to {to} kept in the outbox: {subject}"
            );
            let mut outbox = OUTBOX.lock().expect("the outbox");
            outbox.push(mail);
            let over = outbox.len().saturating_sub(KEPT);
            outbox.drain(..over);
            Ok(())
        }
    }
}

/// One mail to Resend's API at `api`, as the account `key` names. Anything
/// but a success is an error with Resend's own words.
pub async fn through_resend(api: &str, key: &str, mail: &Mail) -> Result<()> {
    let answer = reqwest::Client::new()
        .post(format!("{api}/emails"))
        .bearer_auth(key)
        .json(&serde_json::json!({
            "from": from(),
            "to": [mail.to],
            "subject": mail.subject,
            "text": mail.body,
        }))
        .send()
        .await
        .map_err(failed)?;
    if answer.status().is_success() {
        return Ok(());
    }
    let status = answer.status();
    let said = answer.text().await.unwrap_or_default();
    Err(failed(format!("Resend answered {status}: {said}")))
}

/// The mail kept for `to`, oldest first.
pub fn outbox(to: &str) -> Vec<Mail> {
    let outbox = OUTBOX.lock().expect("the outbox");
    outbox
        .iter()
        .filter(|mail| mail.to.eq_ignore_ascii_case(to))
        .cloned()
        .collect()
}

fn escaped(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

/// `GET /dev/mailbox`: the outbox, newest first. Not routed in a deploy.
pub async fn mailbox() -> Html<String> {
    let outbox = OUTBOX.lock().expect("the outbox");
    let mut page = String::from("<!doctype html><title>Mailbox</title><h1>Mailbox</h1>");
    if outbox.is_empty() {
        page.push_str("<p>No mail yet.</p>");
    }
    for mail in outbox.iter().rev() {
        page.push_str(&format!(
            "<article><h2>{}</h2><p>To: {}</p><pre>{}</pre></article><hr>",
            escaped(&mail.subject),
            escaped(&mail.to),
            escaped(&mail.body),
        ));
    }
    Html(page)
}
