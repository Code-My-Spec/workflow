//! A person at the app, without a browser: `visit` a page, `fill_in` its
//! fields, `click_button` or `click_link`, and assert on what the next page
//! shows. A button sends the form it is in, as the page's own HTML says to,
//! so a test fails when the page lacks the field or the button it names.
use axum_test::TestServer;
use scraper::{ElementRef, Html, Selector};

/// A page this browser is on.
pub struct Visit<'a> {
    browser: &'a TestServer,
    /// The page's address.
    pub path: String,
    /// The page, as HTML.
    pub html: String,
    filled: Vec<(String, String)>,
}

/// Goes to `path`, following where it sends the browser.
pub async fn visit<'a>(browser: &'a TestServer, path: &str) -> Visit<'a> {
    arrive(browser, browser.get(path).await, path).await
}

async fn arrive<'a>(
    browser: &'a TestServer,
    mut answer: axum_test::TestResponse,
    path: &str,
) -> Visit<'a> {
    let mut path = path.to_string();
    for _ in 0..5 {
        let Some(to) = answer.maybe_header("location") else {
            break;
        };
        path = to.to_str().expect("an address").to_string();
        answer = browser.get(&path).await;
    }
    Visit {
        browser,
        path,
        html: answer.text(),
        filled: Vec::new(),
    }
}

fn select(css: &str) -> Selector {
    Selector::parse(css).unwrap_or_else(|_| panic!("`{css}` is not a selector"))
}

/// An element's words as a person reads them: no script or style, and runs
/// of space as one.
fn words(element: ElementRef) -> String {
    let unseen = |name: &str| matches!(name, "script" | "style" | "template");
    let mut text = String::new();
    for node in element.descendants() {
        let Some(piece) = node.value().as_text() else {
            continue;
        };
        let hidden = node
            .ancestors()
            .filter_map(|a| a.value().as_element())
            .any(|e| unseen(e.name()));
        if !hidden {
            text.push_str(piece);
            text.push(' ');
        }
    }
    text.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// What a button says: its words, or an `<input type=submit>`'s value.
fn says(button: ElementRef) -> String {
    match button.value().attr("value") {
        Some(value) if button.value().name() == "input" => value.to_string(),
        _ => words(button),
    }
}

/// Whether `field` is what a person would call this control: its label, its
/// placeholder, or failing those its name.
fn called(form: ElementRef, control: ElementRef, field: &str) -> bool {
    let attr = |name| control.value().attr(name) == Some(field);
    let labelled = form.select(&select("label")).any(|label| {
        words(label) == field
            && (label
                .value()
                .attr("for")
                .is_some_and(|id| attr_is(control, "id", id))
                || label
                    .descendants()
                    .any(|inside| inside.id() == control.id()))
    });
    labelled || attr("placeholder") || attr("aria-label") || attr("name")
}

fn attr_is(element: ElementRef, name: &str, value: &str) -> bool {
    element.value().attr(name) == Some(value)
}

/// What a form sends when `button` is pressed, with `filled` typed in:
/// its method, its address, and its fields by name.
fn form_of(
    html: &str,
    path: &str,
    button: &str,
    filled: &[(String, String)],
) -> (String, String, Vec<(String, String)>) {
    let page = Html::parse_document(html);
    let buttons = select("button, input[type=submit]");
    let all: Vec<_> = page.select(&buttons).collect();
    let named: Vec<_> = all.iter().filter(|b| says(**b) == button).collect();
    let [pressed] = named[..] else {
        let there: Vec<_> = all.iter().map(|b| says(*b)).collect();
        panic!(
            "{} buttons say \"{button}\" on {path}; its buttons: {there:?}",
            named.len()
        );
    };
    let form = pressed
        .ancestors()
        .filter_map(ElementRef::wrap)
        .find(|e| e.value().name() == "form")
        .unwrap_or_else(|| panic!("the button \"{button}\" on {path} is in no form"));

    let controls: Vec<_> = form.select(&select("input, select, textarea")).collect();
    let mut fields = Vec::new();
    for control in &controls {
        let element = control.value();
        let Some(name) = element.attr("name") else {
            continue;
        };
        let kind = element.attr("type").unwrap_or("text");
        let value = match element.name() {
            "textarea" => words(*control),
            "select" => {
                let options: Vec<_> = control.select(&select("option")).collect();
                let chosen = options
                    .iter()
                    .find(|o| o.value().attr("selected").is_some())
                    .or(options.first());
                chosen.map_or(String::new(), |o| {
                    o.value().attr("value").map_or(words(*o), str::to_string)
                })
            }
            _ if matches!(kind, "submit" | "button" | "file") => continue,
            _ if matches!(kind, "checkbox" | "radio") && element.attr("checked").is_none() => {
                continue
            }
            _ => element.attr("value").unwrap_or_default().to_string(),
        };
        fields.push((name.to_string(), value));
    }

    for (field, value) in filled {
        let control = controls
            .iter()
            .find(|control| called(form, **control, field))
            .unwrap_or_else(|| {
                let there: Vec<_> = controls
                    .iter()
                    .filter_map(|c| c.value().attr("placeholder").or(c.value().attr("name")))
                    .collect();
                panic!("the form of \"{button}\" on {path} has no field \"{field}\"; its fields: {there:?}")
            });
        let name = control.value().attr("name").unwrap_or_else(|| {
            panic!("the field \"{field}\" on {path} has no name, so it sends nothing")
        });
        fields.retain(|(has, _)| has != name);
        fields.push((name.to_string(), value.clone()));
    }

    let method = form.value().attr("method").unwrap_or("get").to_lowercase();
    let action = form.value().attr("action").unwrap_or(path).to_string();
    (method, action, fields)
}

impl<'a> Visit<'a> {
    /// Types `value` into the field a person would call `field`: its label
    /// or its placeholder. It is sent by the next `click_button`, which must
    /// be a button of the form the field is in.
    pub fn fill_in(mut self, field: &str, value: &str) -> Self {
        self.filled.push((field.to_string(), value.to_string()));
        self
    }

    /// Presses the button that says `button`, sending its form, and arrives
    /// where the app sends the browser.
    pub async fn click_button(self, button: &str) -> Visit<'a> {
        let (method, action, fields) = form_of(&self.html, &self.path, button, &self.filled);
        let answer = match method.as_str() {
            "post" => self.browser.post(&action).form(&fields).await,
            _ => self.browser.get(&action).add_query_params(&fields).await,
        };
        arrive(self.browser, answer, &action).await
    }

    /// Follows the link that says `link`.
    pub async fn click_link(self, link: &str) -> Visit<'a> {
        let to = {
            let page = Html::parse_document(&self.html);
            let links: Vec<_> = page.select(&select("a[href]")).collect();
            let named: Vec<_> = links.iter().filter(|a| words(**a) == link).collect();
            let [followed] = named[..] else {
                let there: Vec<_> = links.iter().map(|a| words(*a)).collect();
                panic!(
                    "{} links say \"{link}\" on {}; its links: {there:?}",
                    named.len(),
                    self.path
                );
            };
            followed
                .value()
                .attr("href")
                .expect("an address")
                .to_string()
        };
        visit(self.browser, &to).await
    }

    /// Whether something matching `css` shows `text`.
    pub fn has(&self, css: &str, text: &str) -> bool {
        let page = Html::parse_document(&self.html);
        let found = page.select(&select(css)).any(|e| words(e).contains(text));
        found
    }

    /// Everything the page says, with runs of space as one.
    pub fn text(&self) -> String {
        let page = Html::parse_document(&self.html);
        let said = page.select(&select("body")).map(words).collect();
        said
    }

    /// Fails unless something matching `css` shows `text`.
    pub fn assert_has(self, css: &str, text: &str) -> Self {
        assert!(
            self.has(css, text),
            "nothing matching `{css}` shows \"{text}\" on {}, which says: {}",
            self.path,
            self.text()
        );
        self
    }

    /// Fails if something matching `css` shows `text`.
    pub fn refute_has(self, css: &str, text: &str) -> Self {
        assert!(
            !self.has(css, text),
            "`{css}` shows \"{text}\" on {}, which says: {}",
            self.path,
            self.text()
        );
        self
    }
}
