use crate::common;

// A real browser signs up by the mailed link: what no fetched page can show.
// A journey's stage tests are written the same way, in `tests/journeys/`.
#[test]
fn a_browser_signs_up_by_the_mailed_link() {
    common::walk("first-visit", &["signs-up-by-a-mailed-link"]);
}

// The page wakes up in the browser, for a member the app's given has signed
// up: the stage before is not walked again.
#[test]
fn the_page_wakes_up_in_a_browser() {
    common::walk(
        "first-visit",
        &["signs-up-by-a-mailed-link", "the-page-wakes-up"],
    );
}
