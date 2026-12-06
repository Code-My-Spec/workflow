---
name: phoenix-contexts-qa
description: Gives QA what a test may call in a Phoenix project built on contexts and Ecto: context functions and fixtures for setup, never Repo. Read it before writing a test's setup or a test of a context.
---

# Phoenix contexts, for QA

| Writing... | Do | Don't |
|---|---|---|
| A context test | `use <App>.DataCase`, import fixtures, call the context's public functions | Call `Repo` or a private module to check the result |
| Setup for a page test | Call a public context function, or a fixture, for state the person does not make on this page | `Repo.insert!/1`, or seeding the state the criterion is about |
| An assertion on a page | Read the page | `assert <App>.Things.get_thing!(scope, id).name == "x"` |

The app's public API, where the web qa skill speaks of one, is its contexts'
public functions.

## Example

```elixir
test "task-title: criterion 1 saving a task with no title is refused", %{scope: scope} do
  assert {:error, changeset} = Tasks.create_task(scope, %{title: ""})
  assert "title is required" in errors_on(changeset).title
end
```

Where the project's files and this one disagree, the project's files win.
