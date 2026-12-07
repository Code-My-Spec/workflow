//! How often one address may send the forms that sign a person in or mail
//! them: a guess at a password or a link, or a flood of mail, runs out of
//! tries. Counted in this process's memory, a minute at a time.
use std::{
    collections::HashMap,
    net::SocketAddr,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use axum::{
    extract::{ConnectInfo, Request, State},
    http::{Method, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
};

/// The forms that are counted, by their server function's address.
const COUNTED: [&str; 4] = [
    "/api/sign_up",
    "/api/request_link",
    "/api/use_link",
    "/api/sign_in",
];

/// How many of them one address may send in a minute.
const TRIES: u32 = 10;
const MINUTE: Duration = Duration::from_secs(60);

/// Each address's minute: when it began, and the tries in it.
#[derive(Clone, Default)]
pub struct Limits(Arc<Mutex<HashMap<String, (Instant, u32)>>>);

impl Limits {
    /// Counts one try by `who`, and says whether it is still within the limit.
    pub fn allows(&self, who: &str) -> bool {
        let now = Instant::now();
        let mut minutes = self.0.lock().expect("the limits");
        // Forget the minutes that are over, so the map stays small.
        minutes.retain(|_, (began, _)| now.duration_since(*began) < MINUTE);
        let (_, tries) = minutes.entry(who.to_string()).or_insert((now, 0));
        *tries += 1;
        *tries <= TRIES
    }
}

/// The address a request comes from. A deploy's proxy writes it last in
/// `x-forwarded-for`; whatever comes before that is the sender's own claim.
fn who(request: &Request) -> String {
    let forwarded = request
        .headers()
        .get("x-forwarded-for")
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.rsplit(',').next())
        .map(|address| address.trim().to_string());
    let connected = request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|ConnectInfo(address)| address.ip().to_string());
    forwarded.or(connected).unwrap_or_default()
}

/// Refuses a counted form from an address over its limit (429). Only in a
/// deploy: while developing and testing every request comes from one address.
pub async fn limit(State(limits): State<Limits>, request: Request, next: Next) -> Response {
    let counted = request.method() == Method::POST && COUNTED.contains(&request.uri().path());
    if counted && std::env::var("DEPLOY_HOST").is_ok() && !limits.allows(&who(&request)) {
        return (
            StatusCode::TOO_MANY_REQUESTS,
            "Too many tries. Wait a minute and try again.",
        )
            .into_response();
    }
    next.run(request).await
}
