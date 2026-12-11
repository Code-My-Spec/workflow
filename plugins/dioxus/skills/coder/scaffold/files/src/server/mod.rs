//! The server half: the app's rules and data, a module per record, and the
//! router that carries the pages. Nothing here is compiled for the browser.
pub mod forms;
#[cfg(debug_assertions)]
pub mod givens;
pub mod health;
pub mod limits;
pub mod login_links;
pub mod mail;
pub mod session;
pub mod telemetry;
pub mod users;

use axum::{
    http::{HeaderName, HeaderValue},
    routing::get,
    Extension, Router,
};
use sqlx::PgPool;
use tower_http::{
    request_id::{MakeRequestUuid, PropagateRequestIdLayer, SetRequestIdLayer},
    set_header::SetResponseHeaderLayer,
    trace::{DefaultOnResponse, TraceLayer},
};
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
    #[error("mail: {0}")]
    Mail(String),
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

/// The address people reach the app at, for a link in a mail: the deploy's
/// host, else where this process serves.
pub fn address() -> String {
    match std::env::var("DEPLOY_HOST") {
        Ok(host) => format!("https://{host}"),
        Err(_) => format!(
            "http://{}",
            dioxus::cli_config::fullstack_address_or_localhost()
        ),
    }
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

    let mut app = dioxus::server::router(crate::ui::App).route("/health", get(health::health));
    // Never in a deploy: the mail there is people's own.
    if std::env::var("DEPLOY_HOST").is_err() {
        app = app.route("/dev/mailbox", get(mail::mailbox));
        // Where a journey's walk starts after a stage.
        #[cfg(debug_assertions)]
        {
            app = app.route(
                "/dev/given/{journey}/{stage}",
                axum::routing::post(givens::given),
            );
        }
    }

    // What every answer tells the browser: take the content type as given,
    // show the app in no other site's frame, and send other sites no more
    // than this one's name.
    Ok(app
        .layer(sessions)
        // The debug build's devtools socket asks for this on every page. It
        // is no page: a plain 404 out here, past the session layer, so it
        // never takes a notice another request has left, nor saves a
        // session that was loaded before the notice was written.
        .route(
            "/_dioxus",
            get(|| async { axum::http::StatusCode::NOT_FOUND }),
        )
        .layer(header("x-content-type-options", "nosniff"))
        .layer(header("x-frame-options", "DENY"))
        .layer(header("referrer-policy", "strict-origin-when-cross-origin"))
        .layer(SetResponseHeaderLayer::if_not_present(
            HeaderName::from_static("content-security-policy"),
            content_from(),
        ))
        // A sign-in or mail form sent too often from one address is refused (429).
        .layer(axum::middleware::from_fn_with_state(
            limits::Limits::default(),
            limits::limit,
        ))
        // A form or server function another site's page sends is refused
        // (403): the browser says where a request comes from. Outermost but
        // the pool, so nothing of the app runs for one.
        .layer(tower_http::csrf::CsrfLayer::new())
        // One span and one log line a request, under an id of its own that
        // the answer carries back as `x-request-id`.
        .layer(PropagateRequestIdLayer::x_request_id())
        .layer(
            TraceLayer::new_for_http()
                .make_span_with(request_span)
                .on_response(DefaultOnResponse::new().level(tracing::Level::INFO)),
        )
        .layer(SetRequestIdLayer::x_request_id(MakeRequestUuid))
        .layer(Extension(db)))
}

/// Where a page may take its parts from: this app alone, shown in no other
/// site's frame, its forms sent nowhere else. Scripts written into the page
/// and made from text stay allowed: Dioxus wakes a page with both.
fn content_from() -> HeaderValue {
    // While developing, `dx` adds its own to the page: a rebuild notice in a
    // font from Google, and hot reload over a socket.
    let (font_styles, fonts, sockets) = if cfg!(debug_assertions) {
        (
            " https://fonts.googleapis.com",
            " https://fonts.gstatic.com",
            " ws: wss:",
        )
    } else {
        ("", "", "")
    };
    let policy = format!(
        "default-src 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; \
         style-src 'self' 'unsafe-inline'{font_styles}; font-src 'self'{fonts}; \
         img-src 'self' data:; connect-src 'self'{sockets}; object-src 'none'; \
         base-uri 'self'; form-action 'self'; frame-ancestors 'none'"
    );
    HeaderValue::from_str(&policy).expect("a policy")
}

fn request_span(request: &axum::http::Request<axum::body::Body>) -> tracing::Span {
    let id = request
        .headers()
        .get("x-request-id")
        .and_then(|id| id.to_str().ok())
        .unwrap_or_default();
    tracing::info_span!(
        "request",
        method = %request.method(),
        path = request.uri().path(),
        request_id = id,
    )
}

fn header(name: &'static str, value: &'static str) -> SetResponseHeaderLayer<HeaderValue> {
    SetResponseHeaderLayer::if_not_present(
        HeaderName::from_static(name),
        HeaderValue::from_static(value),
    )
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

    // A release serves on its own, so a deploy's stop lets the requests under
    // way finish: `dioxus::serve` in a release has no way to be stopped.
    if !cfg!(debug_assertions) {
        // Started and stopped outside the runtime: its sending blocks.
        let telemetry = telemetry::start().expect("telemetry");
        let served = tokio::runtime::Runtime::new()
            .expect("a runtime")
            .block_on(async {
                let db = connect().await?;
                MIGRATOR.run(&db).await?;
                let address = dioxus::cli_config::fullstack_address_or_localhost();
                let listener = tokio::net::TcpListener::bind(address).await?;
                let app = router(db).await?;
                // With the address each request comes from, for `limits`.
                axum::serve(
                    listener,
                    app.into_make_service_with_connect_info::<std::net::SocketAddr>(),
                )
                .with_graceful_shutdown(stopped())
                .await?;
                anyhow::Ok(())
            });
        telemetry.stop();
        if let Err(e) = served {
            eprintln!("serve: {e:#}");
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

/// Done when the process is told to stop: a deploy's SIGTERM, or ctrl-c.
async fn stopped() {
    use tokio::signal::unix::{signal, SignalKind};
    let mut term = signal(SignalKind::terminate()).expect("a SIGTERM handler");
    tokio::select! {
        _ = term.recv() => {}
        _ = tokio::signal::ctrl_c() => {}
    }
}
