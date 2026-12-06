//! One crate compiled twice: `ui` for the browser (feature `web`) and the
//! server (feature `server`); `server` for the server only.
#[cfg(feature = "server")]
pub mod server;
pub mod ui;

pub fn run() {
    #[cfg(feature = "server")]
    server::run();

    #[cfg(not(feature = "server"))]
    dioxus::launch(ui::App);
}
