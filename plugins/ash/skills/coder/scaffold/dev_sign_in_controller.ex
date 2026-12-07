# Compiled only where the dev routes are: absent from a release, not disabled in one.
if Application.compile_env(:my_app, :dev_routes) do
  defmodule MyAppWeb.DevSignInController do
    @moduledoc """
    A sign-in link for QA and the design pass, with no sign-in pages and no mailbox.

      * `POST /dev/sign-up` with an `email`: finds that user, or registers
        them, and answers `email`, `user_id` and a `sign_in_url`.
      * `GET /dev/sign-in/:token`: what that URL opens. It signs the browser in
        and sends it to `/dev/signed-in`, which says who they are.

    A new user is registered by AshAuthentication's own magic link strategy: a
    token for the email, redeemed by `sign_in_with_magic_link`, as the mailed
    link does. The URL's token is the user's own token, as an API client sends
    it in a bearer header; opening it puts that token in the session, as the
    auth controller does after any sign-in. It is not the magic link itself,
    which refuses someone who registered with a password and has not confirmed.
    """
    use MyAppWeb, :controller

    import AshAuthentication.Plug.Helpers, only: [retrieve_from_bearer: 2, store_in_session: 2]

    alias Ash.Resource
    alias AshAuthentication.Info
    alias AshAuthentication.Jwt
    alias AshAuthentication.Strategy
    alias AshAuthentication.Strategy.MagicLink
    alias MyApp.Accounts

    # What AshAuthentication's own reads carry, to pass the user's policies.
    @as_authentication [context: %{private: %{ash_authentication?: true}}]

    def register(conn, %{"email" => email}) when is_binary(email) and email != "" do
      with {:ok, user} <- find_or_register(email),
           {:ok, token, _claims} <- Jwt.token_for_user(user) do
        json(conn, %{
          email: to_string(user.email),
          user_id: user.id,
          # Absolute: the caller hands it straight to a browser.
          sign_in_url: url(~p"/dev/sign-in/#{token}")
        })
      else
        _refused -> refuse(conn, :unprocessable_entity, "could not register #{email}")
      end
    end

    def register(conn, _params), do: refuse(conn, :unprocessable_entity, "sign-up needs an email")

    def show(conn, %{"token" => token}) do
      conn
      |> put_req_header("authorization", "Bearer " <> token)
      |> retrieve_from_bearer(:my_app)
      |> sign_in(token)
    end

    defp sign_in(%{assigns: %{current_user: %{} = user}} = conn, token) do
      conn
      |> store_in_session(Resource.put_metadata(user, :token, token))
      # A LiveView, not the static home page: the design skill's shot.sh waits
      # for the page's socket to connect before it goes on.
      |> redirect(to: ~p"/dev/signed-in")
    end

    defp sign_in(conn, _token), do: refuse(conn, :unauthorized, "no user has that token")

    defp find_or_register(email) do
      case Accounts.get_user_by_email(email, [not_found_error?: false] ++ @as_authentication) do
        {:ok, nil} -> register_by_magic_link(email)
        found -> found
      end
    end

    defp register_by_magic_link(email) do
      strategy = Info.strategy!(Accounts.User, :magic_link)

      with {:ok, token} <- MagicLink.request_token_for_identity(strategy, email),
           do: Strategy.action(strategy, :sign_in, %{"token" => token})
    end

    defp refuse(conn, status, reason), do: conn |> put_status(status) |> json(%{error: reason})
  end

  defmodule MyAppWeb.DevSignedInLive do
    @moduledoc "Where a `sign_in_url` lands: says who the browser is now signed in as."
    use MyAppWeb, :live_view

    on_mount {MyAppWeb.LiveUserAuth, :live_user_required}

    @impl true
    def render(assigns) do
      ~H"""
      <Layouts.app flash={@flash}>
        <p id="signed-in-as">Signed in as {@current_user.email}</p>
        <.link navigate={~p"/"}>Home</.link>
      </Layouts.app>
      """
    end
  end
end
