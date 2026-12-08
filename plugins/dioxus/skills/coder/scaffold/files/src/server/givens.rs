//! Where a journey's walk stands after each of its stages, made through the
//! app's own functions, so a stage's test starts there instead of walking
//! every stage before it (`common::walk`, `browser/world.ts`). A given sends
//! the mail the walk would have sent: a later stage may open it.
//!
//! Only in a debug build, and never routed in a deploy.
use std::collections::BTreeMap;

use axum::{extract::Path, http::StatusCode, Extension, Json};
use sqlx::PgPool;

use super::{login_links, refuse, users, Result};

/// Where a walk stands after a stage.
#[derive(Debug, Default, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Start {
    /// Each signed-in person's email, and the address they are on.
    pub signed_in: BTreeMap<String, String>,
    /// The addresses the walk had kept, under the names its stages use.
    pub links: BTreeMap<String, String>,
}

/// The state `journey`'s walk leaves after `stage`. A journey is an arm here
/// and a function below, which makes its stages in order and stops after
/// the one asked for.
pub async fn after(db: &PgPool, journey: &str, stage: &str) -> Result<Start> {
    match journey {
        "first-visit" => first_visit(db, stage).await,
        _ => refuse(&format!("no givens for the journey {journey}")),
    }
}

async fn first_visit(db: &PgPool, stage: &str) -> Result<Start> {
    let mut start = Start::default();
    // signs-up-by-a-mailed-link
    let member = users::register(db, "A Member", "member@example.com").await?;
    login_links::send(db, &member).await?;
    users::confirm(db, &member).await?;
    start.signed_in.insert(member.email, "/".into());
    if stage == "signs-up-by-a-mailed-link" {
        return Ok(start);
    }
    refuse(&format!("no given after {stage} of first-visit"))
}

/// `POST /dev/given/{journey}/{stage}`: makes the state, mails each person
/// signed in there a new link to sign in with, and answers where the walk
/// stands.
pub async fn given(
    Path((journey, stage)): Path<(String, String)>,
    Extension(db): Extension<PgPool>,
) -> std::result::Result<Json<Start>, (StatusCode, String)> {
    let made = async {
        let start = after(&db, &journey, &stage).await?;
        for email in start.signed_in.keys() {
            login_links::request(&db, email).await?;
        }
        Ok::<_, super::Error>(start)
    };
    made.await
        .map(Json)
        .map_err(|e| (StatusCode::UNPROCESSABLE_ENTITY, e.to_string()))
}
