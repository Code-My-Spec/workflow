# Sign-in, users and accounts

Users and accounts are Ash resources. Sign-in is AshAuthentication's, never
`mix phx.gen.auth` and never `mix cms_gen.accounts`.

## Users

- Installed once with `mix igniter.install ash_authentication_phoenix`, and a strategy added with `mix ash_authentication.add_strategy <strategy>` (`magic_link` unless the story says otherwise).
- The user resource is `<App>.Accounts.User`, with its token resource beside it. Change it as any resource: codegen, migrate, commit.
- The router's `ash_authentication_live_session` assigns `current_user`. A LiveView that needs a signed-in person goes in that session with `on_mount {<App>Web.LiveUserAuth, :live_user_required}`; pass `socket.assigns.current_user` as the `actor` of every call.

## Accounts

An account is a resource in `<App>.Accounts`, with a membership resource
joining it to users. A resource whose rows belong to one account declares it:

```elixir
multitenancy do
  strategy :attribute
  attribute :account_id
end

relationships do
  belongs_to :account, MyApp.Accounts.Account, allow_nil?: false
end

policies do
  policy always() do
    authorize_if expr(exists(account.memberships, user_id == ^actor(:id)))
  end
end
```

Multitenancy only scopes rows to the tenant it is given. It does not check
that the actor belongs to that account: without the membership policy, anyone
signed in can write into any account by naming it. The account needs
`has_many :memberships` for it.

- Every call for such a resource passes `tenant: account.id` beside `actor:`, a form too: `form_to_create_task(actor: user, tenant: account.id)`. A call with no tenant is refused, which is the point.
- Which accounts a person may act in is that membership policy, on every resource with a tenant, never a check in the page.
- Never add an `account_id` filter by hand in a caller.

## What stays Ecto

OAuth integrations and the feedback widget come from `mix cms_gen.integrations`,
`mix cms_gen.integration_provider` and `mix cms_gen.feedback_widget`, as plain
Ecto contexts. They need a user: give them the Ash user's id, and read the user
through `<App>.Accounts`' code interface.
