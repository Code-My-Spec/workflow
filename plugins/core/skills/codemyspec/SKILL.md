---
name: codemyspec
description: Orients a person or agent in a CodeMySpec project, giving the loop, the roles, the step order for each kind of work and where files live. Read it in a first session in a CodeMySpec project, before handing work in, when a story is stuck, or on meeting a .code_my_spec/stories/ folder and wondering what it is for.
---

# CodeMySpec

Find your role below, then read the step order for your kind of work.

## The loop

A person says what they want. The chat writes it down with them, the project
manager hands it in as a work, and the loop walks the work through its steps:
one agent writes a failing test, another makes it pass, the loop checks it, a
reviewer reads it, and the loop lands it in the main copy. A work is always
running, waiting on a person, done, or stopped with the reason.

## Roles

- **Owner.** The person whose project it is. Approves a journey's demo and gives the go for prod. Nobody decides for the owner unless the owner has said how, because the work is theirs.
- **Chat.** The agent the person talks to. It has only `say` and `inbox`, so all it learns reaches the loop through the manager. It interviews before anything is built: see the interview skill.
- **Project manager.** The one agent that stays running. Its tools are `hand_in`, `record`, `decide`, `look`, `tell` and `stop`; a session at POST /mcp/manager gets those six plus `say` and `inbox`. It never writes code or reads the repository, so it only keeps track of works. See the manager skill.
- **QA.** Writes one test for the next criterion of a story or journey and commits it. The test must fail against the code as it stands, so that its passing shows new work. See the qa skill.
- **Coder.** Makes the failing test pass, or fixes an issue with a test that fails without the fix. Commits with git and ends its turn.
- **Reviewer.** Reads the diff since the branch it is told and changes nothing, so what it passes is what lands. Calls `decide` once: pass, or fail with a note.

## Step order

- **Story**, one criterion at a time: `specify` (QA), `run` (the test must fail), `work` (coder), `certify`, `review`, `promote`.
- **Journey**, one stage at a time: as a story, with `demo` and `approve` (the owner) between `review` and `promote`.
- **Issue**: `fix` (coder), `certify`, `review`, `promote`. No QA, because the coder's own test shows the fix.
- **Provision**: `go` (prod only, the owner), `provision`, then for a failing step `fix`, `certify`, `review`, `promote`.

A failed step goes back with its note. After a work lands (push, ci, uat,
prod), see the devops skill. Prod runs only on the owner's go: it needs the
owner's word, and no agent is ever told it.

## Glossary

- **Work**: one story, issue, journey or provision handed in.
- **Criterion**: one thing the product does that a test can show; a story's are its rules, each followed by one of its scenarios marked `enforce: true`.
- **Scenario**: in a story file, exactly one `happy_path` (what the product does) or `failure_path` (what it refuses), an `id`, and `enforce: true` when it is to be built. Nothing reads a scenario under another key, and a story with no enforced scenario is refused at hand-in.
- **Main copy**: the repository's primary checkout on this machine (the first line of `git worktree list`), where work lands.
- **Note**: what a failed step says must change.
- **Recipe**: a `just` recipe the loop calls: `run`, `certify`, `ci`, `demo` and `provision`, given a directory to write SARIF to, and `copy-setup` and `copy-teardown`, run in a work's copy once it is cut and before it is removed. A project with no `copy-setup` has its works stopped, saying so.

## Example

```yaml
title: A task needs a title
workflow: Keep a task list
story: As a user, I want every task named, so that I can find it again.
rules:
  - rule: A task needs a title.
    scenarios:
      - failure_path: Saving a task with no title is refused with "title is required".
        enforce: true
```

Its one criterion: `A task needs a title. Saving a task with no title is
refused with "title is required".`

## Where files live

In the project's main copy:

- `.code_my_spec/stories/<id>.yml`: one story, shaped as above, with any open questions.
- `workflows/<workflow>.yml`: a name and its story ids in order.
- `issues/<id>.yml` and `provisions/<id>.yml`: each issue and provision handed in.
- `personas.yml`, with `personas/<name>.md` for research.
- `justfile`: the recipes the loop calls.

## When stuck

- Ask, never guess, because a guess becomes a test: the chat `say`s the question to the manager and reads answers with `inbox`; the manager `look`s at a work for its step, its note and why it stopped.
- A stopped work needs a person, and goes in again only when one says so.
- A failure of the loop itself, such as a record refused because the main copy has uncommitted changes, goes to the person in plain words and never in as an issue, because no coder in the project can fix it.
- `drills.md`, beside this file: before releasing the loop, a brief or a skill, and once a week, for how to drill the loop end to end on a real app.

## Plugins

A project runs with an ordered list of plugins, chosen by its type: `core` (this one, the loop's own rules), `hosting`, one for its language and one for each framework. A Phoenix project is `core`, `hosting`, `elixir`, `phoenix-web`, `phoenix-contexts`; an Ash project has `ash` in place of the last. To support another language or framework, write a plugin for it and add a project type that lists it.

A plugin is one Claude Code plugin folder: `.claude-plugin/plugin.json` (name, description, version) and `skills/<role>/SKILL.md`, where the role is `manager`, `coder`, `qa`, `reviewer` or `chat`; the loop gives each agent its role's folder from every plugin that has one. At its root, optionally: a plain file `guards` lists the paths a reviewer is shown changes to, one per line, with `*` starting a suffix (`*_spex.ex`); a plain file `tests` lists the folders the project's tests are in (`test` with none); `.mcp.json` names MCP servers; `workflows/*.json` adds kinds of work. Where two plugins name the same workflow or MCP server, the later wins. Every recipe and agent shell gets `CODEMYSPEC_PLUGINS` (every plugin folder, joined by `:`) and `CODEMYSPEC_PLUGIN_<NAME>` for each (`CODEMYSPEC_PLUGIN_PHOENIX_WEB`).

The project's `justfile` holds the recipes the loop calls: `copy-setup` and `copy-teardown`, and `run`, `certify`, `ci`, `demo` and `provision`, each given a directory and writing its SARIF files there.

## Read next

1. Your other skills, as your brief lists them: one for the project's language, and one for each framework it uses. This file is the loop's rules; they are how the work is done in this project's stack.
2. The project's `.code_my_spec/skills/`, and `.code_my_spec/knowledge/<skill>/` for each skill you read.

Where the project's files and a skill disagree, the project's files win.
