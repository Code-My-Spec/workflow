# Test data

Records a test needs first are made by generators in `test/support/`, in one
module for the app, with `Ash.Generator`. (Two modules that `use Ash.Generator`
cannot both be imported whole: each defines `generate/1` and `generate_many/2`.)

```elixir
defmodule MyApp.Generators do
  use Ash.Generator

  def task(opts \\ []) do
    changeset_generator(MyApp.Tasks.Task, :create,
      defaults: [title: sequence(:task_title, &"Task #{&1}")],
      overrides: opts,
      actor: opts[:actor],
      tenant: opts[:tenant]
    )
  end

  # Registering is allowed only through sign-in, so the first user is made unauthorized.
  def user(opts \\ []) do
    changeset_generator(MyApp.Accounts.User, :register_with_password,
      defaults: [
        email: sequence(:user_email, &"user#{&1}@example.com"),
        password: "password1234",
        password_confirmation: "password1234"
      ],
      overrides: opts,
      authorize?: false
    )
  end
end
```

```elixir
import MyApp.Generators

user = generate(user())
task = generate(task(actor: user, tenant: account.id))
tasks = generate_many(task(actor: user, tenant: account.id), 3)
```

- Prefer `changeset_generator`, which runs the action, so its validations, changes and policies run and the record is one the app could really have made.
- Use `seed_generator` only for state no action can make (a record in a past state, an imported row), and say why in a comment.
- A spec's given calls a generator; the spec itself never does (`specs.md` in the web qa skill).
- Give every generated value that must be unique across tests (an email) a `System.unique_integer` value as an override: a `sequence` starts again at 0 in each test process, so two tests running at once make the same one.
- A test of a resource with multitenancy passes the `tenant` to the generator and to every call.
- A page test signs a generated user in with `conn |> Phoenix.ConnTest.init_test_session(%{}) |> AshAuthentication.Plug.Helpers.store_in_session(user)`.
