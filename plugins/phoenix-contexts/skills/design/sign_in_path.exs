# Prints a one-time path that signs a browser in as the user with this email,
# registering the user first if there is none:
#   mix run "$CODEMYSPEC_PLUGIN_PHOENIX_CONTEXTS/skills/design/sign_in_path.exs" <email>
# For an app whose auth is `mix phx.gen.auth`'s, with its names unchanged.
[email] = System.argv()
app = Mix.Project.config()[:app] |> to_string() |> Macro.camelize()
accounts = Module.concat(app, "Accounts")

user =
  accounts.get_user_by_email(email) ||
    with {:ok, user} <- accounts.register_user(%{email: email}), do: user

{token, user_token} = Module.concat(accounts, "UserToken").build_email_token(user, "login")
Module.concat(app, "Repo").insert!(user_token)
IO.puts("/users/log-in/" <> token)
