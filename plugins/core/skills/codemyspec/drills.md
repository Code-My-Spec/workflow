# Drills

A drill takes one feature from a person's words to landed, working code on a
real app, through the same doors a customer uses. Tests assert on code we
thought about. A drill finds what nobody thought to assert.

## When

- Before the loop, a brief, a skill or the generator is released.
- Once a week regardless. A loop that only ever builds itself drifts.

## Before

1. **Fix every known defect first.** A drill run over a known defect finds
   that defect again and nothing else.
2. **The drill app.** The standing one is the owner's school fun-fair auction:
   people put items up, other people bid. It is a real app the owner wants, so every
   drill adds a real feature to it. When the generator has changed, also drill
   on a fresh `mix cms.new <name>` in a scratch folder. Never a customer's
   checkout, never the loop's own repository.
3. **Its checks pass by hand.** `just certify <dir>` exits 0 and leaves SARIF
   files in `<dir>`.
4. **The service points at it.** `config.json` names the app as the manager's
   repository. One service runs one project.

## The stations

Each is a real door. Go through it as its real user would.

| # | Station | Door | Passes when |
|---|---|---|---|
| 1 | Interview | a chat session with the `interview` skill | the person's feature is read back as workflow, story, rules and scenarios, and sent with `say` |
| 2 | Record | the manager, by itself | the story file is committed to the main copy in the shape the chat sent |
| 3 | Build | the manager hands it in | QA's test failed first, the coder made it pass, certify and review passed |
| 4 | Land | promote | the main copy has the merge and its suite is green |
| 5 | Use | a browser on the running app | a person can do what the story says |
| 6 | Ask | a chat session with the `project-status` skill | the chat reports what happened, truthfully |

Run at least one story that needs a database table and a page. Run one more
while the first is in flight.

## Rules

- **Only the real doors.** Never call the loop's functions to get past a stuck
  station. The stuck station is the finding.
- **Do not stop at the first break.** Write it down, step round it by hand in
  the smallest way, and go on, so one drill names every break and not the
  first.
- **Read every agent's turns**, not only the ones that failed. An agent that
  got there by a strange road is a finding too.
- **Time and count.** For each station: worked or broke, minutes, agent turns.
- **Every finding becomes a story or an issue for the manager.** The loop
  fixes itself; then the drill is run again.

## Done

A drill passes when every station passes with no help by hand. Until then it
is a list of findings.

## The record

One file per drill in `workflow/drills/<date>.md`: the app, the stories, the
table of stations with their result, minutes and turns, and the findings with
the story or issue each became.
