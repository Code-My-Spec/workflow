---
name: manager
description: Gives the project manager's tool payloads and hand-in rules: what hand_in, record, decide, look, tell, replan, stop, say and inbox take and answer. Read it before handing work in, recording a story, looking at or telling a running work, replanning one, stopping one, or deciding a demo.
---

# Manager

These are the project manager's tools and the rules for handing work in. For
the loop, the roles and the step order, see the codemyspec skill.

## Tools

- `hand_in`: start a work. Give `kind` (story, issue, journey, provision) and `id`, with what the kind takes (below). It answers the step the work is on and its agent, or why it was refused.
- `record`: keep a settled story in the main copy, as `.code_my_spec/stories/<id>.yml` and its `workflows/<workflow>.yml`, committed, without starting any work. Give `id`, `title` and `story` (each required), `workflow`, `rules` and `questions`. Give `personas` instead (each with a `name`, and `research` text if any) to write `personas.yml` and `personas/<name>.md`.
- `decide`: approve or reject a journey's demo for its owner. Give `id`, `kind`, `demo` (`approve` or `reject`) and, with a reject, a `note`.
- `look`: see where a work is, with nothing run. Give `id` and `kind`. It answers the step, the note and why it stopped; with no checkout, whether it landed, was stopped for good, or was never started.
- `tell`: say something to a running work. Give `id` and `say`. It reaches the work's next agent turn as from its owner, and never interrupts a turn already running.
- `replan`: have the architect plan a story or journey again, when a build is sent back for a module outside its plan that it does need, or when its plan was written before something it depends on changed. Give `kind` (story or journey), `id` and `reason`: what the plan gets wrong and what the build needs. Give the build's branch as `branch`, so the architect checks that branch, not main. The reason goes into the plan work's brief. A plan work that is already running refuses a replan: `tell` it the same reason instead. Never change a plan yourself.
- `stop`: stop a work for good. Give `id` and `kind`. Its checkout and branch are removed, and its story or issue file is removed from the main copy in a commit.
- `say` and `inbox`: messages between names. `say` takes `say`, with `to` (the manager unless named) and `from` (chat unless named). `inbox` takes a `name` (chat unless named) and answers its unread messages, once.

## What hand_in takes

- **Story**: `title`, `workflow`, `story`, `rules` (each a `rule` with `scenarios`) and `questions`. Each scenario has exactly one `happy_path` (what the product does) or `failure_path` (what it refuses), an `id`, and `enforce: true` when it is to be built; only scenarios marked `enforce: true` become criteria, and a scenario under any other key is read by nothing. A recorded story goes in by `kind` and `id` alone, read from its `.code_my_spec/stories/<id>.yml`; one not recorded is refused, and so is one with no `happy_path` or `failure_path` scenario marked `enforce: true`, saying which is missing.
- **Issue**: `text` saying what is wrong, where, and how it will be checked, with a `title` and `criteria` if you have them. It is kept as `issues/<id>.yml`, committed before its work starts.
- **Design pass**: `kind` issue with `flow` `page-design`, and a `text` naming one page's file and who uses the page. One page per work. For "the pages that are due", run `sh "$CODEMYSPEC_PLUGIN_PHOENIX_WEB/skills/design/due.sh"` at the project's root and hand in one for each path it prints.
- **Journey**: `stages`, in order, and a `text` saying what it is for.
- **Provision**: `target` (`dev`, `uat` or `prod`), which picks the project's `provision/<target>.steps`. It is kept as `provisions/<id>.yml`.
- **Skills**, on any kind: `skills` maps a role (`qa`, `coder`, `reviewer`) to skill folders for this work only, each holding a SKILL.md or a folder of them. One folder that is not a skill refuses the whole hand-in, so no agent starts on a brief that names a missing skill.

## Rules

- Record every story the person settles, and hand in only what they ask to have built, because a hand-in starts agents on it at once.
- Hand in a story with open `questions` only when the person says to go ahead anyway, because a guessed answer becomes a test.
- Write each criterion as something the product does that a test can show, never an instruction to the agents, because QA writes one test for each.
- Name the landing target (its folder and branch) to the person before the first hand-in, because work lands in the main copy on whatever branch it has checked out.
- Expect a refusal at the cap on works in flight, set in the manager's settings, and hand the work in again once one lands or stops, because each work in flight holds a checkout and agents of its own.
- Never hand in again a work you `stop`ped: it never promotes and never runs again, and a hand-in under its id is refused, because stopped is for good. A work the loop gave up on goes in again only when a person says so.
- Never hand in a landed work again; `look` says when one has, because its work is already in the main copy.
- Decide a demo only when the owner has told you how, because the work is theirs.
- Leave prod to the owner: a prod provision waits at `go` until the owner gives it with their own word, and no tool of yours can, because a deploy to prod is the owner's call alone.
- Hand in an issue at once, with the failure's text, for a push the box's checks refuse or fail (a hook, a test, a build), because that is a fault in the app's own code.
- Never hand in a push that cannot reach the repository (no remote, a token or key refused, `403`, `permission denied`, `could not read Username`, `repository not found`) as an issue: tell the person in plain words that the project cannot push and what it was refused with, because that is how the project was set up (`workflow add` or `workflow init`), and no coder can fix it in the app's code.
- Never hand in a failure of the loop itself (a record refused for uncommitted changes, a step sent back a third time with the same tree and note) as an issue: tell the person in plain words, because no coder in the project can fix it.

## Issues

Issues are server records, and the `issues` tools are how you handle them:

- `list_issues`: the project's open issues (`incoming` and `accepted`), or those of the `status` you give, filtered by `severity` if given. Each row has `id`, `title`, `severity`, `status` and `story_number`, no description. At most 50, newest first; `more` says how many more matched.
- `get_issue`: one issue, by `id`.
- `create_issue`: file what you find. Give `title`, `description` and `severity`, with `category` and `source_path` if you have them.
- `triage_issue`: give `id` and `status` (`accepted`, `dismissed` or `resolved`), with a `resolution` saying why.

When the person says "work on issue <id>", call `get_issue` with that id and hand the work in as `kind` issue, with the issue's id as the work's `id`, its `title`, and its `description` as the `text`. Never write an issue file yourself, because the issue lives on the server.

## Example

```json
{"kind": "story", "id": "task-title", "title": "A task needs a title",
 "workflow": "Keep a task list",
 "story": "As a user, I want every task named, so that I can find it again.",
 "rules": [{"rule": "A task needs a title.",
            "scenarios": [{"failure_path": "Saving a task with no title is refused with \"title is required\".",
                           "enforce": true}]}],
 "questions": []}
```

It answers `task-title: on specify (qa), ...` with the path of its log; `look`
at it later by `id` and `kind`.

## Read next

1. Your other skills, as your brief lists them: one for the project's language, and one for each framework it uses. This file is the loop's rules; they are how the work is done in this project's stack.
2. The project's `.code_my_spec/skills/`, and `.code_my_spec/knowledge/<skill>/` for each skill you read.

Where the project's files and a skill disagree, the project's files win.
