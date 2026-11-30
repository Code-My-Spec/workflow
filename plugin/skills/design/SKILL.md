---
name: design
description: Gives the designer and the design reviewer the design pass on one page (screenshots, ranked problems, the edit, the `Design-Pass:` trailer) and the shape of a project's design system. Read it when a work is a design pass, when a page must be made to look and read right, or when asked which pages are due a pass.
---

# Design

One page per pass. A pass ends in a commit and a before and after pair, not a
plan. It edits the page's own template against the running app, on real data.

## The design system

A project's design system is the folder `design-system/` at its root, or, in a
project that has none yet, the file `DESIGN.md`. Read it before the first pass,
and use only what it gives. The folder is laid out like this:

- `README.md`: the voice, colour, type, space, shape, components and icons, as rules.
- `tokens.css` and `tokens.json`: every token, by role (`color-primary`, `radius-box`). `api/tokens.md` lists them.
- `components/<Name>/README.md` and `preview.html`: one folder per component, what it is for, its variants, and a static rendition.
- `assets/` and `fonts/`: logos, icons and typefaces.
- `manifest.json`: every file above, by path.

Tokens own how a thing looks. Components own its markup and its variants, named
by meaning and never by colour. Pages own content and layout only. Style by
role token, never by a hex value, so one change of theme reaches every page. A
pattern used twice becomes a function component, and gets its folder.

A project with neither has no design system: say so and stop, because a pass
with nothing to hold a page to is only taste.

## The pass

0. **Prove the browser.** Open the running app with the browser the qa skill names and take one screenshot. If it fails, change nothing and say so. A pass nobody saw render is a guess.
1. **Look for leftovers.** `git status --short`: a run that died leaves edits. Keep them only if they are good, and say so.
2. **Orient.** A menu's name is not a page's title. Find the page's file from the router. Find its tests by its `id` and `data-*` values, its module name and its route.
3. **Before.** `sh "$CODEMYSPEC_PLUGIN/skills/design/shot.sh" <url> <the work's evidence folder> before [email]`, run at the project's root against your own running server. With an email it signs the browser in as that user first (the project's sample user, or a new one), with no sign-in pages and no mailbox. It leaves `before-390.png` and `before-1440.png`, taken after the LiveView's socket connects, and prints the path the browser ended on and whether the page scrolls sideways. Read both lines: a shot of the sign-in page passes for the right one. The sign-in is for `mix phx.gen.auth`'s auth with its names unchanged; where the project renamed them, look in its router for a dev sign-in route (`POST /dev/sign-up` answers a `sign_in_url`), open that, and leave the email off.
4. **Read the data** the page shows, without writing any. Several design problems are data problems: an empty column, a count that includes what is closed, a default filter that hides the one thing that matters.
5. **Rank the problems** by what each costs the person using the page, and write them down first. For every column, badge and control ask: does it vary, does anyone act on it, would they miss it? Fix the top three, or say why not.
6. **Edit the template directly.** Compile before the next screenshot. Use only the design system's tokens and components.
7. **After.** The same command with `after`. Click through the other states without saving.
8. **Tests.** Run every test that names the page's `id` or `data-*` values, and the project's certify recipe.
9. **Commit** with the trailer `Design-Pass: <path of the page's file>`, one line per page file.

## What a pass judges by

- Structure before styling. An index is one row or card per thing, linking to it. Detail, history and rarely used controls live on the show page. A form is its own page. A page that is one record with one form is already the right structure: fix its controls and wording instead.
- A pass that only polishes while the page's biggest problem stands has failed.
- Lead with what the person came for. Plain words, no decoration. A count that filters ("6 waiting on you") beats a long list.
- A badge that says the same word on every row is noise: show it on the exceptions.
- Fold machine noise into one muted, expandable line, and keep people's words prominent.
- Check the empty case and the long case.
- At 390, `document.documentElement.scrollWidth` must equal the viewport's width. Switch a list's layout on its own width, not the screen's.
- A state colour always comes with a word, an icon or a dot.

## What a pass must keep

- Every `id`, `data-*` and `phx-` hook, because tests and the app find them in the DOM. Before removing any markup, grep the tests for its `id` and `data-*`, and run every file that matches. A control a test clicks goes into a closed `<details>`, not away.
- A test whose assertion the redesign changes may be edited, keeping its intent. Name every one in the commit message.
- Behaviour. Where the data shows a default or a count is wrong, change it, and list it under "For the owner to decide" with the evidence. Do not stop to ask.

## The commit message

It says, in this order: the ranked problems; what changed, one line each; what
the page lost, and whether that is right; the states the data could not show
and how they were checked; the tests run; and, under "For the owner to decide",
any default or behaviour the pass changed. Then the trailer:

    Design-Pass: lib/my_app_web/live/home_live.ex

## Which pages are due

A page is due a pass when the last commit that touched its file has no trailer
naming it. `due.sh`, beside this file, prints every LiveView page that is due,
one path per line, run at the project's root:

    sh "$CODEMYSPEC_PLUGIN/skills/design/due.sh"

So a page changed after its pass is due again, and nothing else keeps the list.
