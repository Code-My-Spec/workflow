//! How a page's form is answered. A form is plain HTML that posts to its
//! server function, so it works before the page has woken up in the browser:
//! the answer is a redirect, with a notice for the page it lands on.
use dioxus::fullstack::Redirect;
use tower_sessions::Session;

use super::{session, Error, Result};

/// Answers a form with what it did. Done: on to `on`, with its notice.
/// Refused: back to `back`, the form's own page, with the refusal's words.
/// Anything else is logged, and the person is told only that it went wrong.
pub async fn answered(session: &Session, back: &str, on: &str, did: Result<String>) -> Redirect {
    let (refusal, text, to) = match did {
        Ok(notice) => (false, notice, on),
        Err(Error::Refused(why)) => (true, why, back),
        Err(other) => {
            dioxus::logger::tracing::error!("{other}");
            (true, "something went wrong".to_string(), back)
        }
    };
    // A notice that cannot be kept is only lost.
    if !text.is_empty() {
        if let Err(e) = session::flash(session, refusal, &text).await {
            dioxus::logger::tracing::error!("{e}");
        }
    }
    Redirect::to(to)
}
