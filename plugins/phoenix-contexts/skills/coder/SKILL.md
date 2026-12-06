---
name: phoenix-contexts-coder
description: Gives the coder and the reviewer where domain code lives in a Phoenix project built on contexts and Ecto: contexts, schemas, changesets, migrations, forms and the standard generators. Read it before adding or changing a context, a schema, a migration or a form.
---

# Phoenix contexts, for the coder

- Domain logic lives in a context, the only public way in to its data. A page calls the context, never `Repo` or a schema.
- A record's rules live in its schema's changeset.
- Look first for an existing context the criterion belongs to, and add a function to it before adding a new context (`architecture_design.md`).

## Example

Criterion: `A task needs a title. Saving a task with no title is refused with
"title is required".` In the schema's changeset:

```elixir
|> validate_required([:title], message: "title is required")
```

## Beside this file

- `architecture_design.md`: before adding a module, for deciding which surface and context it belongs to.
- `conventions.md`: when writing a context, schema, LiveView, route, fixture or migration.
- `forms.md`: when building a LiveView form over a changeset.
- `cms_generators.md`: when a work needs auth, accounts, OAuth integrations or the feedback widget.

Where the project's files and this one disagree, the project's files win.
