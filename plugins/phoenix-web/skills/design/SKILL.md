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

- `README.md`: the brand: voice, colour, type, space, shape, components and icons, as rules.
- `tokens.css` and `tokens.json`: every token, by role (`color-primary`, `radius-box`), in both themes.
- `index.html`: the front page: a cover, the brand book, the tokens in both themes, and the component previews.
- `components/<Name>/README.md` and `preview.html`: one folder per component, what it is for, its variants, and a static rendition.
- `assets/` and `fonts/`: logos, icons and typefaces, only when the project has its own.
- `manifest.json`: every file above, by path.

Tokens own how a thing looks. Components own its markup and its variants, named
by meaning and never by colour. Pages own content and layout only. Style by
role token, never by a hex value, so one change of theme reaches every page. A
pattern used twice becomes a function component, and gets its folder.

A project with neither has no design system: say so and stop, because a pass
with nothing to hold a page to is only taste.

## Writing the design system

When the work is to make or revise the design system, not a pass on one page,
write it on the work's branch:

- Start from what is there: `design-system/`, `DESIGN.md`, or the app's style sheet and core components. Revise a design system in place; never start over unless the owner says so.
- Write `README.md`, `tokens.css`, `tokens.json`, `manifest.json` and `index.html` in `design-system/`, and `assets/` and `fonts/` only when the project has logos, icons or typefaces of its own.
- Give the README and the front page each a short Components section that encourages components the way Phoenix does: a function component with its attrs and slots declared, variants named by meaning, shared ones in the core components file, and a pattern used twice becomes a component. Which components get a folder is yours to choose, and they may come from the core components file.
- If the project had a `DESIGN.md`, remove DESIGN.md on the branch: the folder replaces it.
- Look at your own work. With the browser the qa skill names, take pictures of the front page and each preview, in both themes, then look at them and fix what looks wrong before handing in: unreadable contrast, a missing font, a token with no value, a preview that does not render. Take them again after a fix, and save them in the work's evidence folder, so the pictures are in the work's evidence when you hand in.
- On the same branch, before handing in, see that the project's style sheet takes its tokens from `design-system/tokens.css`: import it in `assets/css/app.css` and point the theme's values at its tokens, in place of the values written there, and edit no page template: a page that only looks right by changing its markup is a component's or a token's job, not this commit's. Commit the change with the trailer `Design-System: design-system/tokens.css`.
- Hand in. The work runs by the `design` workflow: the loop pushes your branch, and the owner sees its design system on the project's design page, marked not yet approved, and approves or rejects it there. One approval puts the folder and the style sheet change on main together: the app merges your branch then, so there is nothing for you to promote. A rejection's note is the owner's words: change what it says, take new pictures, and hand in again.

## The pass

The owner names a page that is already built in their app, and the work's page
shows it as the page being designed. The pass holds it to the design system
approved on main.

With no approved design system on main, the agent does not start. It changes
nothing, tells them there is no approved design system yet, and
points them to making one first, by the steps under Writing the design system.

0. **Prove the browser.** Open the running app with the browser the qa skill names and take one screenshot. If it fails, change nothing and say so. A pass nobody saw render is a guess.
1. **Look for leftovers.** `git status --short`: a run that died leaves edits. Keep them only if they are good, and say so.
2. **Orient.** A menu's name is not a page's title. Find the page's file from the router. Find its tests by its `id` and `data-*` values, its module name and its route.
3. **Before.** Take pictures of the page as it is, before any edit, in the running app, at desktop and phone width, in light and dark: `sh "$CODEMYSPEC_PLUGIN_PHOENIX_WEB/skills/design/shot.sh" <url> <the work's evidence folder> before [email]`, run at the project's root against your own running server. With an email it signs the browser in as that user first (the project's sample user, or a new one), with no sign-in pages and no mailbox. It leaves `before-light-390.png`, `before-light-1440.png`, `before-dark-390.png` and `before-dark-1440.png`, taken after the LiveView's socket connects, and prints the path the browser ended on and whether the page scrolls sideways. Read every line: a shot of the sign-in page passes for the right one. Then look at the pictures yourself, against the design-system/ folder on main and the core components file, and write down where the page departs from them. The before pictures are in the work's evidence when you hand in, because they were saved there. The sign-in is the `skills/design/sign_in_path.exs` of the project's data plugin (`phoenix-contexts` for `mix phx.gen.auth`'s auth with its names unchanged, `ash` for AshAuthentication); where the project's auth differs, look in its router for a dev sign-in route (`POST /dev/sign-up` answers a `sign_in_url`), open that, and leave the email off.
4. **Read the data** the page shows, without writing any. Several design problems are data problems: an empty column, a count that includes what is closed, a default filter that hides the one thing that matters.
5. **Rank the problems** by what each costs the person using the page, and write them down first. For every column, badge and control ask: does it vary, does anyone act on it, would they miss it? Fix the top three, or say why not.
6. **Ask one short round**, before any edit, and wait for the answer: what the page is for, and whether the problems it found are the right ones to fix. When the agent found nothing worth fixing, it says so in that round, with the picture of the page as it is. The owner either names something they want changed, which the pass then fixes, or closes the work. When they closed the work with nothing changed and nothing put on main, the pass ends there, with no edit and no commit.
7. **Edit the page.** On the work's branch, the same agent that took the before pictures edits the page's own template, and anything else the page needs, including defaults and behaviour. Compile before the next screenshot. Use only the design system's tokens and the core components, with no colour, radius, shadow or font set in the page itself. Where the page needs a component or a variant the design system does not have, the agent adds it: once it has added it to the core components file, named by meaning, it runs the tests of every other page that uses a component it changed. No token is changed: where the page needs a token the design system lacks, leave that part as it was and name the token, for a design system revision.
8. **After.** Take after pictures of the page with the same command and `after`, at desktop and phone width, in light and dark. Then look at them, and fix what looks wrong before handing in: unreadable contrast, a sideways scroll at 390, a state the edit broke. Take them again after a fix. Click through the other states without saving. The after pictures are in the work's evidence when you hand in, beside the before ones.
9. **Tests.** Run every test that names the page's `id` or `data-*` values, and the project's certify recipe. Hand in only when the page's tests pass.
    The loop checks the work before they are asked to approve: it runs the project's checks with main merged in, then the template check (`checks/page-design` in this plugin) on the pages named by the `Design-Pass:` trailers of the work's commits, which must find no colour, radius, shadow or font set in the page. Run it yourself before handing in, `sh "$CODEMYSPEC_PLUGIN_PHOENIX_WEB/skills/design/template_check.sh" <the page's files>`, because a red result from either comes back to you with what failed, to fix and hand in again. There is no separate reviewer: these checks and the owner's approval are the review.
10. **Commit** with the trailer `Design-Pass: <path of the page's file>`, one line per page file.
11. **Hand in, and wait for the owner.** The work runs by the loop's `page-design` workflow: interview, answers, certify, approve, promote, ci. The owner looks at the pictures and approves on the work's page; their approval goes to the loop, and the loop's `promote` step puts the work's branch on main. You merge nothing yourself, and nothing reaches main until they approve. Otherwise a rejection in their own words goes back to the agent: the same agent reads it, edits the page again, takes new after pictures, runs the tests and hands in again.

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
- Behaviour. Where the data shows a default or a count is wrong, change it, and list it under "For the owner to decide" with the evidence. After the short round, do not stop to ask again.

## The commit message

It says, in this order: the ranked problems; what changed, one line each; what
the page lost, and whether that is right; the states the data could not show
and how they were checked; the tests run; and, under "For the owner to decide",
any default or behaviour the pass changed. Then the trailer:

    Design-Pass: lib/my_app_web/live/home_live.ex

## What the owner sees

When you hand in, the work's page shows the before and after pictures of the page
at desktop and phone width, in light and dark, from the work's evidence. Beside them it lists, for them to decide:

- what the agent changed beyond the page's look, including defaults and behaviour, from "For the owner to decide";
- which components or variants were added to the core components file;
- and it names any token the page needs that the design system does not have, which a design system revision adds.

So write all three in the commit message, under "For the owner to decide", even when one is "none".

The page finds them like this:

- The pictures are the run kept for the work under `design-pass/<work>`. Keep
  the folder `shot.sh` wrote to as that run's attachments:
  `EVIDENCE_CONTEXT=design-pass/<work> elixir deps/client_utils/priv/evidence.exs run shot --attach <the work's evidence folder> -- true`.
  The page shows each picture by its name, `before-light-390.png` and the rest.
- The three lists are the last lines of your hand-in note, one line each,
  starting `Behaviour:`, `Component:` or `Token needed:`. Write none for an
  empty list; the page then says there is none.

The owner is asked to approve only once the work stands at its `approve` step,
after the system's checks are green. Their Approve on the work's page goes to
the loop as the work's `approve` event, and the loop lands the branch on main
through its `promote` step; the app merges nothing. Their Reject sends you
their note, back at the `interview` step, as a red check does.

## Which pages are due

A page is due a pass when the last commit that touched its file has no trailer
naming it. `due.sh`, beside this file, prints every LiveView page that is due,
one path per line, run at the project's root:

    sh "$CODEMYSPEC_PLUGIN_PHOENIX_WEB/skills/design/due.sh"

So a page changed after its pass is due again, and nothing else keeps the list.
