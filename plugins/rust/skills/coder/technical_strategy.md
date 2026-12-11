# Choosing a Library

When a work needs something the project's dependencies do not yet do, decide
whether to add a library or write the code in the project. Read the project's
`Cargo.toml` and any decision records it keeps first, and do not decide again what
is already decided there.

## Common categories

- **Testing.** Integration framework, browser approach, test-data strategy.
- **Deployment.** Hosting target, release process (see the devops skill).
- **Infrastructure.** Caching, background jobs, file storage, search.
- **Integrations.** Third-party APIs, payment processing, auth providers.

## Research each topic (cursory)

1. Search crates.io and lib.rs for crates. Prefer one with a release in the last year and a 1.0 or wide use.
2. Skim the leading crate's README and its docs.rs page at the newest version.
3. Weigh it against the work's criteria and the project's size.
4. Pick one option, or note "no library: write project-local code".

Do not over-research: one work needs one decision, not a survey.

## Recording the decision

If the project keeps decision records, add one for the choice with these
sections:

- **Status**: Accepted, Proposed, or Superseded.
- **Context**: why this decision is needed.
- **Decision**: what was chosen and why.
- **Consequences**: tradeoffs and follow-on work.

An **Options Considered** section, with pros and cons, helps when the choice was
not obvious. If an earlier decision is wrong for the project now, mark it
Superseded and write its replacement, so the old reasoning stays readable.

## Out of scope

- **Choices below the library level** (an algorithm, a data structure). Those
  live in the code and its tests, not in a decision record.
