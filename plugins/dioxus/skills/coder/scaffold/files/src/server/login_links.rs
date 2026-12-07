//! Sign-in links: a member signs in by a link mailed to them. A link works
//! once, for 15 minutes, and is kept as the hash of its token.
use argon2::password_hash::rand_core::{OsRng, RngCore};
use sha2::{Digest, Sha256};
use sqlx::PgPool;

use super::{
    mail, refuse,
    users::{self, User},
    Result,
};

/// What a link that cannot be used is answered with, whatever the reason.
const SPENT: &str = "That sign-in link is invalid or has expired.";

fn hashed(token: &str) -> String {
    Sha256::digest(token.as_bytes())
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

/// Mails the member a new link to sign in with.
pub async fn send(db: &PgPool, user: &User) -> Result<()> {
    let mut bytes = [0u8; 32];
    OsRng.fill_bytes(&mut bytes);
    let token: String = bytes.iter().map(|byte| format!("{byte:02x}")).collect();
    sqlx::query("insert into login_links (token_hash, user_id) values ($1, $2)")
        .bind(hashed(&token))
        .bind(user.id)
        .execute(db)
        .await?;
    let link = format!("{}/sign-in/{token}", super::address());
    let body = format!(
        "Hello {},\n\nSign in to __title__ with this link:\n\n{link}\n\nIt works once, for 15 minutes. If you did not ask for it, ignore this mail.\n",
        user.name
    );
    mail::send(&user.email, "Your sign-in link", &body).await
}

/// How many links a member can have waiting: asking for more mails nothing
/// until one is used or runs out, so nobody's inbox can be flooded.
const WAITING: i64 = 5;

/// Mails a link to the member with this email. It does nothing for an email
/// that is no member's, or a member with `WAITING` links already: the page
/// says the same either way.
pub async fn request(db: &PgPool, email: &str) -> Result<()> {
    let Some(user) = users::find_by_email(db, &email.trim().to_lowercase()).await? else {
        return Ok(());
    };
    let waiting: i64 = sqlx::query_scalar(
        "select count(*) from login_links
         where user_id = $1 and created_at > now() - interval '15 minutes'",
    )
    .bind(user.id)
    .fetch_one(db)
    .await?;
    if waiting >= WAITING {
        return Ok(());
    }
    send(db, &user).await
}

/// Whose link this is, while it can still be used.
pub async fn owner(db: &PgPool, token: &str) -> Result<Option<User>> {
    Ok(sqlx::query_as(
        "select u.id, u.email, u.name, u.password_hash from login_links l
         join users u on u.id = l.user_id
         where l.token_hash = $1 and l.created_at > now() - interval '15 minutes'",
    )
    .bind(hashed(token))
    .fetch_optional(db)
    .await?)
}

/// Uses the link up, and answers with its member, whose email it confirms.
pub async fn redeem(db: &PgPool, token: &str) -> Result<User> {
    let used: Option<i64> = sqlx::query_scalar(
        "delete from login_links
         where token_hash = $1 and created_at > now() - interval '15 minutes'
         returning user_id",
    )
    .bind(hashed(token))
    .fetch_optional(db)
    .await?;
    let Some(id) = used else {
        return refuse(SPENT);
    };
    let Some(user) = users::find(db, id).await? else {
        return refuse(SPENT);
    };
    users::confirm(db, &user).await?;
    Ok(user)
}
