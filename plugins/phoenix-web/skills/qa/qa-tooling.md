# QA tooling for a Phoenix app

Which tool to use for which route, how to log in with `agent-browser`, and how
to build the data a test or a look at the page needs.

## Pick the tool by the route's pipeline

Read the router: the pipeline a route is in decides the tool.

| Route | Tool | Auth |
|---|---|---|
| `:browser` (LiveViews, pages, forms) | `agent-browser` | Log in through the login form |
| `:api` (JSON, webhooks) | curl (see the qa skill's `curl.md`) | API key, bearer token or signature header |

- Never use curl on a route behind `:browser` and `:require_authenticated_user`, because session auth needs signed cookies and a CSRF token, and scraping them tests the scraper.
- Never use the browser on an `:api` route, because there is nothing to click or see.

The test you commit is an ExUnit test (`Phoenix.LiveViewTest` or
`Phoenix.ConnTest`); the browser is for seeing the page as a person does. Start
the app as SKILL.md says, in the same command as your browser steps.

## Logging in with phx.gen.auth

`/users/log-in` renders two forms: `#login_form_magic` (email only, sends a
link) and `#login_form_password` (email and password). Use the password form.

```
agent-browser open http://localhost:4123/users/log-in
agent-browser snapshot -i
agent-browser fill <email ref> qa@example.com
agent-browser fill <password ref> "hello world!"
agent-browser click <"Log in and stay logged in" ref>
agent-browser snapshot -i
```

- Take the refs from the snapshot of the page you are on, and snapshot again after any navigation, because refs from an earlier page are stale.
- With a session already present the email field is read-only; check with `agent-browser eval "document.querySelector('#login_form_password_email')?.hasAttribute('readonly')"` and skip filling it when true.
- Log out by clicking the `a[href='/users/log-out']` link; Phoenix's JS sends it as a DELETE.

## Building data

In a test, build the data in its `setup` with the app's context functions
(`Accounts.register_user/1`, not `Repo.insert/1`), because a test that skips the
changesets proves nothing about them.

To look at a page by hand, a seed script under `priv/repo/` (say
`qa_seeds.exs`, run with `mix run priv/repo/qa_seeds.exs`) does the same:

- One `.exs` that does everything, never a loop of `mix run -e` calls, because each call boots the whole app.
- Context functions, not `Repo` writes, so validations and side effects run.
- Idempotent: look a record up before creating it, because you will run it more than once.
- Print the logins and URLs it made at the end.
- Commit it, or delete it before your turn ends, because an uncommitted file stops the work.

`phx.gen.auth` refuses a password login until the user is confirmed; confirm
in the seed through a login token:

```elixir
{:ok, user} = Accounts.register_user(%{email: email})
{token, user_token} = UserToken.build_email_token(user, "login")
Repo.insert!(user_token)
{:ok, {user, _}} = Accounts.login_user_by_magic_link(token)
{:ok, {user, _}} = Accounts.update_user_password(user, %{password: "hello world!"})
```

The password minimum is 12 characters; `"hello world!"` is exactly 12. Make two
users (an owner and a member) when a criterion is about who sees what.

## Pitfalls

| Problem | Cause | Fix |
|---|---|---|
| The form submits and nothing happens | The magic-link form was filled | Use the `#login_form_password` fields |
| "Invalid email or password" | The user is not confirmed | Confirm through a login token, as above |
| A ref does nothing | The page changed since the snapshot | `agent-browser snapshot -i` again |
| A protected route answers 302 | Not logged in | Expected: assert the redirect to `/users/log-in` |
