use crate::common;

// A real browser signs up by the mailed link, and the page wakes up there:
// what no fetched page can show. A journey's stage tests are written the same
// way, in `tests/journeys/`.
#[test]
fn a_browser_signs_up_and_the_page_wakes_up() {
    common::walk(
        "first-visit",
        &["signs-up-by-a-mailed-link", "the-page-wakes-up"],
    );
}
