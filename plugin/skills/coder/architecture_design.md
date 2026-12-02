# Deciding Where Code Belongs

Before building a story's criterion or a fix, decide which components carry it.
Do not redesign the app for one criterion: fit the change into the components
that are already there, and add one only when none fits.

## For each criterion, decide

- **Surface**: what screen or endpoint the person uses. A LiveView or a
  Controller.
- **Context**: what domain logic does the work. A Phoenix context module, the
  only public way in to its data.
- **Children**: the schemas, modules or sub-contexts the context is made of.
  They stay behind the context.

Look first for an existing context the criterion belongs to, and read its public
functions. Add a function to it before adding a new context, because a context
per criterion scatters one domain across many modules.

## Naming

- Contexts: `<App>.<ContextName>` (e.g. `MyApp.Accounts`).
- Children: `<App>.<Context>.<Child>` (e.g. `MyApp.Accounts.User`).
- Surface: `<App>Web.<Name>Live` or `<App>Web.<Name>Controller`.

## Dependencies

- A surface calls contexts, never a schema's Repo directly.
- A context never calls the web layer.
- A dependency between two contexts goes one way only; a cycle means one of them
  holds what belongs to the other. See `boundary.md` for how a project enforces
  this at compile time.

## Anti-patterns

- **A new context for every story.** Stories about the same things share a
  context.
- **A context with no caller.** Code nothing uses is not done work; remove it or
  wire it to the surface that needs it.
