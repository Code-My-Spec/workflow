use crate::common::*;

// The deploy reads this: the database answers, and a version is named.
#[sqlx::test]
async fn health_answers_with_the_database_and_a_version(db: PgPool) {
    let browser = browse(&db).await;
    let res = browser.get("/health").await;
    assert_eq!(res.status_code(), 200);
    let body = res.text();
    assert!(body.contains(r#""status":"ok""#), "{body}");
    assert!(body.contains(r#""database":"ok""#), "{body}");
    assert!(body.contains(r#""version":""#), "{body}");
}
