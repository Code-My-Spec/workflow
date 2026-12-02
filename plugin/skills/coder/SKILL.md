---
name: coder
description: Gives the coder and the reviewer their rules, how a fix or a criterion is built and committed, what certify checks and what a review judges by. Read it when fixing an issue, when building a story's criteria, when reviewing a work, or when deciding where code belongs.
---

# Code

These are the rules for the coder who builds a work and the reviewer who reads
it. For the loop, the roles and the step order, see the codemyspec skill.

## Your turn as the coder

- On `work` (a story or a journey) you get its failing tests: make them pass. On `fix` (an issue) you get what to fix: add a test that fails without your fix, unless the work's text says what the check is, because that test is what shows the fix is real. On a provision's `fix`, make the failing `just provision` step pass.
- Build this work's criteria only, as your first message gives them, and nothing from another `.code_my_spec/stories/*.yml` in the checkout, because those are other works'.
- Never weaken, skip or delete a test to get green, because a silenced test lets the fault land.
- Run `just certify <an empty temporary directory>` before you commit. The loop merges the main copy's branch and runs it after your turn, and a red sends the work back to you with its note; only a red twice at the same tree counts.
- When you are told the work is in a directory of the checkout, run mix there with `env -C <that directory> mix ...`, because a `cd` does not carry between your commands.
- Commit everything with git before your turn ends, because nothing the loop does runs on a dirty tree: you are told to commit what you left.
- Never commit a scratch file or a path `.gitignore` names, and never `git add -f`, because the next run rewrites it and the work stops dirty. If you did, take it out with `git rm --cached <path>` and commit that.
- Keep no credentials in a commit, a recipe or a steps file, because a recipe reads them from the environment at run time.
- Keep to the house style a story's or journey's brief gives, because its reviewer is given the same rule. An issue's reviewer asks whether the fix is lean, so change only what the issue names.

A note that comes back (from `certify`, `review` or `ci`) says what must change.
Change that, certify again and commit. `Merging <branch> conflicts` means merge
that branch yourself, resolve, and commit.

## Your turn as the reviewer

- Change nothing, because what you pass is what lands. You have `read` and `bash`.
- Read the diff since the branch you are told: `git diff <branch>...HEAD`.
- Judge the work against its own criteria, as your first message gives them, and no other story file, because the other `.code_my_spec/stories/*.yml` are other works'.
- Ask, for a story or journey: does it meet each criterion, does each have a test that fails without it, does it keep to the rule its writers were given? For an issue: does it fix what was asked, does its test fail without the fix, is it lean?
- Read the facts the loop puts beside your note (what changed, changes to the test boundary and its guards such as `test/support` and `mix.exs`, tests changed after QA last wrote them, criteria QA called already met) as information: they block nothing, so the judgement is yours.
- Call `decide` once: pass, or fail with a note saying what must change, because the note is all the coder gets back.

## Example

Story `task-title`, criterion 1: `A task needs a title. Saving a task with no
title is refused with "title is required".` QA committed a failing test named
`task-title: criterion 1 saving a task with no title is refused`. The coder adds,
in the schema's changeset:

```elixir
|> validate_required([:title], message: "title is required")
```

runs `just certify` into an empty temporary directory, sees it pass, commits,
and ends the turn. The reviewer runs `git diff dev...HEAD`, sees the criterion
met by a test that failed without the change, and calls `decide` with pass.

## Beside this file

- `fix_issues.md`: when fixing an issue, for the order of test, fix, certify and commit.
- `architecture_design.md`: before adding a module, for deciding which surface and context it belongs to.
- `conventions.md`: when writing a Phoenix context, schema, LiveView, route, fixture or migration.
- `boundary.md`: when a context's dependencies or exports change, or the `boundary` compiler warns.
- `technical_strategy.md`: when a work needs a library the project does not have yet.
- `phoenix/heex.md`: when writing a HEEx template.
- `phoenix/liveview/patterns.md`: when writing LiveView callbacks, navigation, PubSub or async work.
- `phoenix/liveview/forms.md`: when building a LiveView form.
- `phoenix/liveview/core_components.md`: when writing or using a function component.
- `phoenix/liveview/testing.md`: when testing a LiveView with `Phoenix.LiveViewTest`.
- `phoenix/req/clients.md`: when writing an HTTP client for an outside API with Req.
- `phoenix/req/cassettes.md`: when a test makes an outside HTTP call, for recording it with ReqCassette.
- `phoenix/cms_generators.md`: when a work needs auth, accounts, OAuth integrations or the feedback widget.
- `phoenix/design_ui.md`: when a work sets the project's theme, colors, type, layout or tone.
- `phoenix/ui/daisyui.md`: when using DaisyUI components or themes.
- `phoenix/ui/tailwind.md`: when laying out a page with Tailwind utilities.

## Read next

1. The folder beside this SKILL.md named for the project's framework, if there is one.
2. The project's `.code_my_spec/skills/`, and `.code_my_spec/knowledge/<skill>/` for each skill you read.

Where the project's files and this one disagree, the project's files win.
