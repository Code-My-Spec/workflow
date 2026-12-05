//! `GET /health`: 200 when the database answers, 503 otherwise. The deploy's
//! proxy and CodeMySpec read it after a deploy.
use axum::{http::StatusCode, response::IntoResponse, Extension, Json};
use sqlx::PgPool;

/// The version deployed: the one the deploy named, else the crate's.
fn version() -> String {
    std::env::var("KAMAL_VERSION")
        .map(|v| v.trim_start_matches('v').to_string())
        .unwrap_or_else(|_| env!("CARGO_PKG_VERSION").to_string())
}

pub async fn health(Extension(db): Extension<PgPool>) -> impl IntoResponse {
    let database = match sqlx::query("select 1").execute(&db).await {
        Ok(_) => "ok".to_string(),
        Err(e) => e.to_string(),
    };
    let healthy = database == "ok";
    let status = if healthy {
        StatusCode::OK
    } else {
        StatusCode::SERVICE_UNAVAILABLE
    };
    let body = serde_json::json!({
        "status": if healthy { "ok" } else { "unhealthy" },
        "version": version(),
        "database": database,
    });
    (status, Json(body))
}
