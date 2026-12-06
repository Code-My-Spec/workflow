---
name: ash-coder
description: Gives the coder and the reviewer where domain code lives in an Ash project: domains, resources, actions, policies, the code interface, migrations by codegen, AshPhoenix forms and AshAuthentication. Read it before adding or changing a resource, an action, a policy, a migration or a form.
---

# Ash, for the coder

- Domain logic lives in a resource's actions, reached through its domain's code interface. A page calls the code interface with the `actor`, and the `tenant` where the resource has one, never `Ash.create!` on a changeset it built, and never `Repo`.
- A record's rules live on the resource: `allow_nil?`, validations, and changes on the action. Who may do it lives in the resource's `policies`. Never check either in a LiveView.
- Never write a migration by hand. Change the resource, run `mix ash.codegen <what_changed>`, read the migration it wrote, run `mix ash.migrate`, and commit the migration and `priv/resource_snapshots` with the resource, because certify runs `mix ash.codegen --check` and a resource with no migration is red. Run `mix format` before committing: the project's formatter has Spark's plugin, and certify checks it.
- Look first for an existing resource and domain the criterion belongs to. Add an action before adding a resource, and a resource before adding a domain (`resources.md`).
- Read each Ash package's own rules before using it: `deps/<package>/usage-rules.md` and `deps/<package>/usage-rules/`. They follow the installed version; where they and this file disagree on Ash itself, they win.
- Integrations and the feedback widget are plain Ecto contexts beside the Ash domains, from the same generators a contexts project uses. Leave them as they are.

## Example

Criterion: `A task needs a title. Saving a task with no title is refused with
"title is required".` On the resource:

```elixir
attributes do
  uuid_primary_key :id
  attribute :title, :string, public?: true
end

validations do
  validate present(:title), message: "title is required"
end
```

A change of attribute or table is followed by `mix ash.codegen task_title` and
`mix ash.migrate`; this one changes neither.

## Beside this file

- `resources.md`: before adding a resource, an action, a relationship or a policy, for where each goes and how a page calls it.
- `forms.md`: when building a LiveView form, for `AshPhoenix.Form`.
- `auth_and_accounts.md`: when a work touches sign-in, users, accounts or which account's data a person sees.
- `scaffold.md`: when the project has no app yet, for the installers to run and what to add after them.

Where the project's files and this one disagree, the project's files win.
