//! Who is signed in on this browser: the member's id in a cookie session.
use sqlx::PgPool;
use tower_sessions::Session;

use super::{
    users::{self, User},
    Error, Result,
};

const MEMBER: &str = "member_id";

/// The signed-in member, if there is one.
pub async fn member(db: &PgPool, session: &Session) -> Result<Option<User>> {
    match session.get::<i64>(MEMBER).await.map_err(Error::session)? {
        Some(id) => users::find(db, id).await,
        None => Ok(None),
    }
}

/// The signed-in member, or a refusal for someone signed out.
pub async fn signed_in(db: &PgPool, session: &Session) -> Result<User> {
    match member(db, session).await? {
        Some(user) => Ok(user),
        None => super::refuse("sign in first"),
    }
}

pub async fn sign_in(session: &Session, user: &User) -> Result<()> {
    session.cycle_id().await.map_err(Error::session)?;
    session
        .insert(MEMBER, user.id)
        .await
        .map_err(Error::session)
}

pub async fn sign_out(session: &Session) -> Result<()> {
    session.flush().await.map_err(Error::session)
}
