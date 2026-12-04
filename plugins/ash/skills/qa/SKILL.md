---
name: ash-qa
description: Gives QA what a test may call in an Ash project: the domain's code interface and generators for setup, never Ash or Repo directly from a test of a page. Read it before writing a test's setup or a test of a resource's action.
---

# Ash, for QA

| Writing... | Do | Don't |
|---|---|---|
| A test of an action | Call the domain's code interface with an `actor`, and assert on what it returns | Build a changeset and call `Ash.create!`, or read `Repo` to check the result |
| A test of a policy | Call the code interface as the person who must be refused, and assert `{:error, %Ash.Error.Forbidden{}}` | Pass `authorize?: false` and assert on the data |
| Setup for a page test | A given that makes state through a code interface or a generator (`test_data.md`) | `Ash.Seed.seed!` or `Repo.insert!` in the test itself, or seeding the state the criterion is about |
| An assertion on a page | Read the page | Read the record back through the domain |

The app's public API, where the web qa skill speaks of one, is its domains'
code interfaces. A spec or a journey names neither a domain nor a resource: it
reaches them only through a given.

Run a refused case as the refused person: someone signed in who is not
allowed. A test that passes `authorize?: false` proves nothing about who may do
it, and Ash's own usage rules, which suggest it for tests, do not win here.

- No actor at all is not always `Forbidden`: on an action with `relate_actor` it is `%Ash.Error.Invalid{}`, because the change runs before the policy.
- Test a refusal by calling the action, not `Ash.can?`, which answers true where a policy filters.
- For a resource with multitenancy, test that a person who is not a member of the account is refused there.

Signing in on the page: `/sign-in` holds one form per strategy, each with an
"Email" label, so scope the step to the form (`within("#user-password-sign-in-with-password", ...)`).
There is no `/users/log-in`; the web qa skill's phx.gen.auth notes do not apply.

## Example

```elixir
test "task-title: criterion 1 saving a task with no title is refused", %{user: user} do
  assert {:error, %Ash.Error.Invalid{} = error} = MyApp.Tasks.create_task(%{title: ""}, actor: user)
  assert Exception.message(error) =~ "title is required"
end
```

## Beside this file

- `test_data.md`: when a test needs records to exist first, for generators and givens.

Where the project's files and this one disagree, the project's files win.
