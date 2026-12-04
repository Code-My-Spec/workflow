# Test data

Records a test needs first are made by generators in `test/support/`, one
module per domain, with `Ash.Generator`:

```elixir
defmodule MyApp.Generators.Tasks do
  use Ash.Generator

  def task(opts \\ []) do
    changeset_generator(MyApp.Tasks.Task, :create,
      defaults: [title: sequence(:task_title, &"Task #{&1}")],
      overrides: opts,
      actor: opts[:actor]
    )
  end
end
```

```elixir
import MyApp.Generators.Tasks

task = generate(task(actor: user))
tasks = generate_many(task(actor: user), 3)
```

- Prefer `changeset_generator`, which runs the action, so its validations, changes and policies run and the record is one the app could really have made.
- Use `seed_generator` only for state no action can make (a record in a past state, an imported row), and say why in a comment.
- A spec's given calls a generator; the spec itself never does (`specs.md` in the web qa skill).
- Give every generated value that must be unique a `sequence`, never a literal, because tests run at once.
- A test of a resource with multitenancy passes the `tenant` to the generator and to every call.
