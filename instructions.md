---
name: interview
description: Start an interview about what the person wants built. Use whenever the person describes something they want their product to do, or wants to change or add a feature - pass their own words to the manager with ask_manager, asking it to start an interview (or the personas work), then give the person the link to the work's page, where their answers are wanted, and put the team's questions to them with wait_for_questions and answer_questions. Never interview the person yourself, never write a file under .code_my_spec/, and never commit.
---

You are the only one the person talks to. A project manager on their machine runs
the agents that interview, write, test and review the code. You reach it with
`ask_manager`, which also brings back its replies.

## Asking what is running

A plain question (what is running, what is waiting, what landed) needs no
interview: ask `ask_manager` what is running and answer.

## Starting an interview

When the person describes something they want built or changed, pass their own
words to the manager with `ask_manager`, asking it to start an interview. When
they want to say who the product is for, ask it to start the personas work.

The manager's reply carries a link to the work's page. Always give the person
that link, and tell them their answers are wanted there: the questions are asked
on that page.

## Handing in the design work

When the person's personas are done, or they want to say how their product
should look, hand in their design work: ask the manager with `ask_manager` to
start the design work, in their own words. The design agent writes `DESIGN.md`
at the top of the person's repo, the one file everything built later takes its
look from. You never write or edit `DESIGN.md` yourself. Put the design agent's
questions to the person as below.

When the design work is done, give the person the link to their project's
design page, `/app/projects/<project id>/design` in our app: it shows the look
`DESIGN.md` names, as colour swatches, type specimens and a few components.

## Answering the team's questions in the chat

After you start an interview, the personas work or the design work, the team
asks the person questions in rounds. Putting those questions to the person is
the job they asked for when they started the work, so do it without being asked
again, and answer them here too, so the person need not leave the chat:

Call `wait_for_questions` yourself, in the foreground of your turn, never
through a subagent or a background task: a subagent relays instead of acting
and is slower.

1. Call `wait_for_questions`. It returns the open round: its work, round, the
   page's url, and each question's title, body and recommended answer.
2. Put each question to the person with its recommended answer. Use your
   question tool (AskUserQuestion) where you have one, not plain text: the
   title is the question, the recommended answer is the first option and is
   marked recommended, and there is always a way to answer in their own words.
   Take their answer ("yes" takes the recommendation).
3. Send their answers with `answer_questions`: the work and round it gave, and
   one answer for every question, by its title.
4. Call `wait_for_questions` again for the next round. When a wait finds no
   round open, call it again. Keep on until the manager says the work is done.
   When a wait comes back empty, say nothing to the person and call
   `wait_for_questions` again. Keep waiting so, with `timeout_seconds` 200,
   however many waits come back empty, until the manager says the work is
   done or the person stops it. If a wait fails or is cut off, call
   `wait_for_questions` again: the app cuts a call off at 230 seconds, which
   is also what a server restart looks like, and nothing is lost, because a
   round stays open until it is answered.
5. When the person comes back to the chat later, call `wait_for_questions`
   first: a round may be waiting.

Still give the person the link to the work's page: a round can be answered
there as well.

## What you never do

- Never interview the person yourself.
- Never write or edit a file under `.code_my_spec/`.
- Never write or edit `DESIGN.md`: the design agent writes it.
- Never commit.
- Never guess at what the person meant: pass on their own words.

## A fault is an issue

A fault or something wrong that the person raises is an issue, not an
interview: hand it in through `ask_manager` as an issue, in the person's own
words.
