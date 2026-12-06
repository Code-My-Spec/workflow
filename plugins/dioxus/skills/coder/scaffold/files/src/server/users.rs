//! Members: the app's public API for the `users` table.
use argon2::{
    password_hash::{rand_core::OsRng, PasswordHash, PasswordHasher, PasswordVerifier, SaltString},
    Argon2,
};
use sqlx::PgPool;

use super::{refuse, Result};

#[derive(Debug, Clone, sqlx::FromRow)]
pub struct User {
    pub id: i64,
    pub email: String,
    pub name: String,
    /// None until the member chooses a password.
    pub password_hash: Option<String>,
}

/// Adds a member, who signs in by a mailed link. An email belongs to one member.
pub async fn register(db: &PgPool, name: &str, email: &str) -> Result<User> {
    let email = email.trim().to_lowercase();
    if name.trim().is_empty() {
        return refuse("name is required");
    }
    if !email.contains('@') {
        return refuse("email is not valid");
    }
    if find_by_email(db, &email).await?.is_some() {
        return refuse("that email is already a member");
    }
    Ok(sqlx::query_as(
        "insert into users (email, name) values ($1, $2) returning id, email, name, password_hash",
    )
    .bind(&email)
    .bind(name.trim())
    .fetch_one(db)
    .await?)
}

/// The email is the member's own: they used a link mailed to it.
pub async fn confirm(db: &PgPool, user: &User) -> Result<()> {
    sqlx::query("update users set confirmed_at = coalesce(confirmed_at, now()) where id = $1")
        .bind(user.id)
        .execute(db)
        .await?;
    Ok(())
}

/// Hashing is slow on purpose, so it runs off the threads that serve requests.
async fn hashing<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> T {
    tokio::task::spawn_blocking(work)
        .await
        .expect("the hashing ran")
}

fn hash(password: &str) -> String {
    Argon2::default()
        .hash_password(password.as_bytes(), &SaltString::generate(&mut OsRng))
        .expect("a password hashes")
        .to_string()
}

/// Gives the member a password to sign in with, of at least 8 characters.
pub async fn set_password(db: &PgPool, user: &User, password: &str) -> Result<()> {
    if password.chars().count() < 8 {
        return refuse("password must be at least 8 characters");
    }
    let password = password.to_string();
    let hashed = hashing(move || hash(&password)).await;
    sqlx::query("update users set password_hash = $1 where id = $2")
        .bind(&hashed)
        .bind(user.id)
        .execute(db)
        .await?;
    Ok(())
}

/// The member with this email and password. An unknown email, or a member
/// with no password, takes as long to refuse as a wrong password does, so
/// the wait does not say which emails are members.
pub async fn authenticate(db: &PgPool, email: &str, password: &str) -> Result<User> {
    let found = find_by_email(db, &email.trim().to_lowercase()).await?;
    let kept = found.as_ref().and_then(|user| user.password_hash.clone());
    let password = password.to_string();
    let matches = hashing(move || {
        let kept = kept.unwrap_or_else(|| hash("no member has this password"));
        PasswordHash::new(&kept)
            .map(|kept| {
                Argon2::default()
                    .verify_password(password.as_bytes(), &kept)
                    .is_ok()
            })
            .unwrap_or(false)
    })
    .await;
    match found {
        Some(user) if matches && user.password_hash.is_some() => Ok(user),
        _ => refuse("email and password do not match"),
    }
}

pub async fn find(db: &PgPool, id: i64) -> Result<Option<User>> {
    Ok(
        sqlx::query_as("select id, email, name, password_hash from users where id = $1")
            .bind(id)
            .fetch_optional(db)
            .await?,
    )
}

pub async fn find_by_email(db: &PgPool, email: &str) -> Result<Option<User>> {
    Ok(
        sqlx::query_as("select id, email, name, password_hash from users where email = $1")
            .bind(email)
            .fetch_optional(db)
            .await?,
    )
}

pub async fn count(db: &PgPool) -> Result<i64> {
    Ok(sqlx::query_scalar("select count(*) from users")
        .fetch_one(db)
        .await?)
}
