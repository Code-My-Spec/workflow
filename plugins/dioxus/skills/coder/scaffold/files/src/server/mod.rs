//! The server half: the app's rules and data, a module per record, and the
//! router that carries the pages. Nothing here is compiled for the browser.
pub mod health;
pub mod session;
pub mod users;

use axum::{routing::get, Extension, Router};
use sqlx::PgPool;
use tower_sessions::{cookie::SameSite, Expiry, SessionManagerLayer};
use tower_sessions_sqlx_store::PostgresStore;

/// The migrations in `migrations/`, built into the binary.
pub static MIGRATOR: sqlx::migrate::Migrator = sqlx::migrate!();

/// Why a rule or the database said no.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// A rule refused it. The text is what the person reads.
    #[error("{0}")]
    Refused(String),
    #[error(transparent)]
    Database(#[from] sqlx::Error),
    #[error("session: {0}")]
    Session(String),
}

impl Error {
    pub fn session(e: tower_sessions::session::Error) -> Self {
        Error::Session(e.to_string())
    }
}

/// What a server function answers with: a refusal's own words as a 422, and
/// anything else logged and answered as a plain 500.
impl From<Error> for dioxus::prelude::ServerFnError {
    fn from(e: Error) -> Self {
        let (message, code) = match &e {
            Error::Refused(why) => (why.clone(), 422),
            other => {
                dioxus::logger::tracing::error!("{other}");
                ("something went wrong".to_string(), 500)
            }
        };
        dioxus::prelude::ServerFnError::ServerError {
            message,
            code,
            details: None,
        }
    }
}

pub type Result<T> = std::result::Result<T, Error>;

/// Refuses with the words the person reads.
pub fn refuse<T>(why: &str) -> Result<T> {
    Err(Error::Refused(why.to_string()))
}

/// The pool on the database `DATABASE_URL` names.
pub async fn connect() -> anyhow::Result<PgPool> {
    let url = std::env::var("DATABASE_URL")?;
    Ok(PgPool::connect(&url).await?)
}

/// The whole app on one database: the pages and their server functions,
/// `/health`, and a cookie session kept in the database. The tests build it
/// on a database of their own.
pub async fn router(db: PgPool) -> anyhow::Result<Router> {
    let store = PostgresStore::new(db.clone());
    store.migrate().await?;
    let sessions = SessionManagerLayer::new(store)
        // Only a deploy is served over https.
        .with_secure(std::env::var("DEPLOY_HOST").is_ok())
        .with_same_site(SameSite::Lax)
        .with_expiry(Expiry::OnInactivity(time::Duration::days(30)));

    Ok(dioxus::server::router(crate::ui::App)
        .route("/health", get(health::health))
        .layer(sessions)
        .layer(Extension(db)))
}

/// `__app__ migrate` migrates and stops; with no argument it migrates, then
/// serves on `IP` and `PORT`.
pub fn run() {
    if std::env::args().nth(1).as_deref() == Some("migrate") {
        let migrated = tokio::runtime::Runtime::new()
            .expect("a runtime")
            .block_on(async { anyhow::Ok(MIGRATOR.run(&connect().await?).await?) });
        if let Err(e) = migrated {
            eprintln!("migrate: {e:#}");
            std::process::exit(1);
        }
        return;
    }

    dioxus::serve(|| async move {
        let db = connect().await?;
        MIGRATOR.run(&db).await?;
        router(db).await
    });
}
