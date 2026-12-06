# Domains, resources and actions

## Deciding where code belongs

For each criterion, decide:

- **Surface**: the screen or endpoint the person uses. A LiveView or a controller.
- **Action**: what the person is doing, named for it (`:complete`, `:invite_member`), on the resource that holds the record. One criterion is usually one action, or one rule on an action that is there.
- **Domain**: the group of resources the action's resource belongs to (`MyApp.Tasks`). The domain is the only public way in.

Add to what is there before adding beside it: a validation before a new action,
an action before a new resource, a resource before a new domain. A domain per
criterion scatters one subject across many modules.

## Naming and files

- Domain: `<App>.<Domain>` in `lib/<app>/<domain>.ex`.
- Resource: `<App>.<Domain>.<Resource>` in `lib/<app>/<domain>/<resource>.ex`.
- Every domain is listed in `config :<app>, ash_domains: [...]`.

## A resource

```elixir
defmodule MyApp.Tasks.Task do
  use Ash.Resource,
    domain: MyApp.Tasks,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  postgres do
    table "tasks"
    repo MyApp.Repo
  end

  attributes do
    uuid_primary_key :id
    attribute :title, :string, allow_nil?: false, public?: true
    attribute :done_at, :utc_datetime_usec
    timestamps()
  end

  relationships do
    belongs_to :owner, MyApp.Accounts.User, allow_nil?: false
  end

  actions do
    defaults [:read, :destroy]

    create :create do
      accept [:title]
      change relate_actor(:owner)
    end

    update :complete do
      accept []
      change set_attribute(:done_at, &DateTime.utc_now/0)
    end
  end

  policies do
    policy action_type(:create) do
      authorize_if actor_present()
    end

    policy action_type([:read, :update, :destroy]) do
      authorize_if relates_to_actor_via(:owner)
    end
  end
end
```

## The code interface

Define each action a caller uses on the domain, and call only that:

```elixir
defmodule MyApp.Tasks do
  use Ash.Domain, extensions: [AshPhoenix]

  resources do
    resource MyApp.Tasks.Task do
      define :create_task, action: :create
      define :list_tasks, action: :read
      define :complete_task, action: :complete
    end
  end
end
```

```elixir
{:ok, task} = MyApp.Tasks.create_task(%{title: "Buy milk"}, actor: user)
tasks = MyApp.Tasks.list_tasks!(actor: user)
```

Always pass `actor:`. A call with no actor is a call nobody is allowed to make:
it is refused as `Forbidden`, or as `Invalid` where the action has `relate_actor`.
`authorize?: false` is for seeds and test setup only, never for a page.

## Rules

| Belongs | Where | Never |
|---|---|---|
| What a field must be | attribute options, `validations`, a `validate` on the action | a check in the LiveView |
| What happens on an action | `change` on the action | a function wrapping the action that does more |
| Who may do it | `policies` | an `if` on the user in the page or the caller |
| Which rows a person sees | a policy filter, or the resource's multitenancy | a `where` added by the caller |
| A derived value | `calculations`, `aggregates` | computing it in the template |

## Migrations

1. Change the resource.
2. `mix ash.codegen <short_name_of_the_change>`.
3. Read the migration it wrote in `priv/repo/migrations/`; edit it only to move data.
4. `mix ash.migrate`.
5. Commit the resource, the migration and `priv/resource_snapshots/` together.

`mix ash.codegen --check` exits non-zero when a resource has changes with no
migration. Certify runs it.
