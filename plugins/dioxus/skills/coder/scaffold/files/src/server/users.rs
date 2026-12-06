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
    pub password_hash: String,
}

/// Adds a member. An email belongs to one member, and a password has at
/// least 8 characters.
pub async fn register(db: &PgPool, name: &str, email: &str, password: &str) -> Result<User> {
    let email = email.trim().to_lowercase();
    if name.trim().is_empty() {
        return refuse("name is required");
    }
    if !email.contains('@') {
        return refuse("email is not valid");
    }
    if password.chars().count() < 8 {
        return refuse("password must be at least 8 characters");
    }
    if find_by_email(db, &email).await?.is_some() {
        return refuse("that email is already a member");
    }
    let salt = SaltString::generate(&mut OsRng);
    let hash = Argon2::default()
        .hash_password(password.as_bytes(), &salt)
        .expect("a password hashes")
        .to_string();
    Ok(sqlx::query_as(
        "insert into users (email, name, password_hash) values ($1, $2, $3) returning id, email, name, password_hash",
    )
    .bind(&email)
    .bind(name.trim())
    .bind(&hash)
    .fetch_one(db)
    .await?)
}

/// The member with this email and password.
pub async fn authenticate(db: &PgPool, email: &str, password: &str) -> Result<User> {
    let found = find_by_email(db, &email.trim().to_lowercase()).await?;
    let matches = |user: &User| {
        PasswordHash::new(&user.password_hash)
            .map(|hash| {
                Argon2::default()
                    .verify_password(password.as_bytes(), &hash)
                    .is_ok()
            })
            .unwrap_or(false)
    };
    match found {
        Some(user) if matches(&user) => Ok(user),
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
