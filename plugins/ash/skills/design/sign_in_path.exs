# Prints a path that signs a browser in as the user with this email,
# registering the user first if there is none:
#   mix run "$CODEMYSPEC_PLUGIN_ASH/skills/design/sign_in_path.exs" <email>
# For an app whose auth is AshAuthentication with tokens enabled and the magic
# link strategy (`mix ash_authentication.add_strategy magic_link`), and with
# the dev sign-in route of the ash coder skill's scaffold.md
# (`GET /dev/sign-in/:token`, which lands on a LiveView). A new user is registered as the mailed link
# does it, by the strategy's own sign-in action; the path carries the user's
# own token, which that route puts in the browser's session.
require Ash.Query

[email] = System.argv()
app = Mix.Project.config()[:app]

{resource, strategy} =
  Enum.find_value(AshAuthentication.authenticated_resources(app), fn resource ->
    with {:ok, strategy} <- AshAuthentication.Info.strategy(resource, :magic_link),
         do: {resource, strategy}
  end)

found =
  resource
  |> Ash.Query.filter(^[{strategy.identity_field, email}])
  # What AshAuthentication's own reads carry, to pass the resource's policies.
  |> Ash.Query.set_context(%{private: %{ash_authentication?: true}})
  |> Ash.read_one!()

user =
  found ||
    with {:ok, token} <-
           AshAuthentication.Strategy.MagicLink.request_token_for_identity(strategy, email),
         {:ok, user} <- AshAuthentication.Strategy.action(strategy, :sign_in, %{"token" => token}),
         do: user

{:ok, token, _claims} = AshAuthentication.Jwt.token_for_user(user)
IO.puts("/dev/sign-in/" <> token)
