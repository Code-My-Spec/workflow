use crate::common::*;

// Every answer names its request, so a person's report can be matched to
// the log.
#[sqlx::test]
async fn every_answer_names_its_request(db: PgPool) {
    let browser = browse(&db).await;
    let first = browser.get("/health").await;
    let second = browser.get("/health").await;
    assert_eq!(first.header("x-request-id").len(), 36);
    assert_ne!(first.header("x-request-id"), second.header("x-request-id"));
}

// With a collector named, each request's trace and the log go to it, marked
// with the service's name.
#[sqlx::test]
async fn requests_and_the_log_go_to_the_collector(db: PgPool) {
    use axum::{body::Bytes, extract::Path, routing::post, Router};
    use std::sync::{Arc, Mutex};

    let seen = Arc::new(Mutex::new(Vec::<(String, Vec<u8>)>::new()));
    let kept = seen.clone();
    let collector = Router::new().route(
        "/v1/{signal}",
        post(move |Path(signal): Path<String>, body: Bytes| async move {
            kept.lock().unwrap().push((signal, body.to_vec()));
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, collector).await.unwrap() });

    std::env::set_var("OTEL_EXPORTER_OTLP_ENDPOINT", &address);
    std::env::set_var("OTEL_SERVICE_NAME", "the-app-under-test");
    let telemetry = tokio::task::spawn_blocking(__app__::server::telemetry::start)
        .await
        .unwrap()
        .expect("telemetry");

    let browser = browse(&db).await;
    browser.get("/health").await;
    tokio::task::spawn_blocking(|| telemetry.stop())
        .await
        .unwrap();

    let seen = seen.lock().unwrap();
    let sent = |signal: &str, text: &str| {
        seen.iter()
            .any(|(to, body)| to == signal && String::from_utf8_lossy(body).contains(text))
    };
    assert!(sent("traces", "the-app-under-test"), "no trace sent");
    assert!(
        sent("traces", "/health"),
        "the trace does not name the path"
    );
    assert!(sent("logs", "the-app-under-test"), "no log sent");
}
