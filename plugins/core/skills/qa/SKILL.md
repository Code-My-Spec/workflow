---
name: qa
description: Gives QA the rules for a test, how to name it so the loop finds it for its criterion, where it lives and why it must fail first. Read it when writing the test for a criterion or stage, when specifying a story or journey, or on finding that a criterion is already met.
---

# QA

These are the rules for the one test QA writes for each criterion or stage. For
the loop, the roles and the step order, see the codemyspec skill.

## Your turn

On `specify` you get one criterion of a story, by number (or one stage of a
journey, by its id). Write one test for it, commit it with git, and end your turn. The loop
then runs the project's `just run <dir>` (`run`), and a coder makes the test
pass (`work`).

## Rules

- Put the text `<id>: criterion N` in the test's name, with the work's id and the criterion's number, because the loop finds a criterion's tests only by that text and sends QA after the first number with none. A journey stage is instead one test carrying its stage's id, in the journey's one file, in the journey's order; your framework's skill says how it is tagged.
- Put the test in the project's test folder (the checkout's root, or the directory the work names as its project; your language's skill names the folder), because the loop reads names only from files there.
- Write a criterion that is a page someone uses the way your framework's skill says a page is tested, because such a test reads as the criterion and reaches the app only the way a person does.
- Make the test fail against the code as it stands, because only a test that fails first shows that its passing is new work. A new test that passes at once sends you back to `specify`.
- Run the test and see it fail, for the reason the criterion names, before you commit, because the run step goes red on any failure in the file (another test, a compile error) and moves the work on to the coder with no word to the manager. If it passes, the criterion is already met: say so as below.
- Test this work's criteria only, as your first message gives them, and nothing from another `.code_my_spec/stories/*.yml` in the checkout, because those are other works'.
- Never weaken or twist a test to make it fail, because a test that asserts the wrong thing passes the wrong code.
- Commit everything you change before your turn ends, because nothing the loop does runs on a dirty tree.
- Never commit a scratch file or a path `.gitignore` names, and never `git add -f`, because the next run rewrites it, the tree goes dirty and the work stops. If you did, take it out with `git rm --cached <path>` and commit that.

## When a criterion is already met

If the code already does what the criterion asks, keep the honest test: write
it, commit it, then call `decide` with pass and a note saying it was already met
and why. The criterion counts as met only once that committed test passes;
calling it met with no test committed sends you back to write one. The reviewer
is shown each criterion you called already met.

## A story with a page

When a criterion is a page someone uses, look at it in a real browser with
`agent-browser`: `open <url>`, `snapshot -i` for what is on the page and its
refs, `fill <ref> <text>`, `click <ref>`, and `eval <js>` for what a snapshot
does not show. Nothing is running for you: in the same command as your browser
steps, start the app in the background with `&` on a port of its own, wait until
it answers, and kill it before the command ends, because a server left running
holds the port for the next agent. Use no redirection, because your shell
refuses `>` to a file.

## Example

Criterion 3 of story `onboarding`: `Naming the project lands them on the
overview, with that project.` It is a page, so the test opens the app as a
signed-in person, names the project through the page's own form, and checks
what the overview shows. Its name is `onboarding: criterion 3 naming the project
lands them on the overview`. It fails first because the app does not yet show
the overview. Commit it and end your turn.

A criterion with no page (a function, an endpoint) is an ordinary test beside
the code it tests, with the same `<id>: criterion N` in its name.

## Beside this file

- `curl.md`: when a criterion is an endpoint with no page, such as an API route or a webhook.

## Read next

1. Your other skills, as your brief lists them: one for the project's language, and one for each framework it uses. This file is the loop's rules; they are how the work is done in this project's stack.
2. The project's `.code_my_spec/skills/`, and `.code_my_spec/knowledge/<skill>/` for each skill you read.

Where the project's files and a skill disagree, the project's files win.
