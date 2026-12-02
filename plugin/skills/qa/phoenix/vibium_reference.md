# Driving a browser with vibium

`vibium` is a browser automation CLI, the other browser beside
`agent-browser` (SKILL.md). Use it from your shell when you want what
`agent-browser` does not give as directly: semantic finds, a diff of the page
after an action, saved login state, or waits on text and URLs. It runs a
background browser (a daemon) that keeps the page between commands.

The rules SKILL.md gives for a browser hold here too: nothing is running for
you, so start the app in the background on its own port in the same command as
your browser steps, wait until it answers, and stop both the app and the
browser (`vibium stop`) before the command ends. Your shell refuses `>` to a
file: use the commands' own `-o` options to write files.

## Core workflow

Every walk follows this pattern:

1. **Start**: `vibium start --headless --session <name>` (a session of your
   own, so you never drive another agent's browser; or set `VIBIUM_SESSION`).
2. **Navigate**: `vibium go <url>`.
3. **Map**: `vibium map` lists interactive elements with refs (`@e1`, `@e2`).
4. **Act**: with a ref or a CSS selector, e.g. `vibium click @e1`.
5. **Re-map** after navigation or any change to the page: refs go stale.
6. **Stop**: `vibium stop`.

```
PORT=4123 mix phx.server & pid=$!
for i in $(seq 1 60); do curl -s -o /dev/null localhost:4123/ && break; sleep 1; done
export VIBIUM_SESSION=qa-$$
vibium start --headless
vibium go http://localhost:4123/tasks
vibium map
vibium stop; kill $pid; wait $pid
```

## Commands

| Command | What it does |
|---|---|
| `vibium go <url>` | Go to a URL and print page info |
| `vibium map [--selector <css>]` | Interactive elements with refs, optionally inside one element |
| `vibium diff map` | What appeared and disappeared since the last map |
| `vibium click <sel>` | Click (a ref or CSS selector) |
| `vibium dblclick <sel>` | Double-click |
| `vibium fill <sel> <text>` | Clear a field and type into it |
| `vibium type <sel> <text>` | Type into a field without clearing it |
| `vibium press <key>` / `vibium keys <combo>` | Press a key, or a combination |
| `vibium hover <sel>` / `vibium focus <sel>` | Hover, focus |
| `vibium select <sel> <value>` | Choose an option of a `<select>` |
| `vibium check <sel>` / `vibium uncheck <sel>` | Tick or untick a box |
| `vibium scroll [up\|down]`, `vibium scroll into-view <sel>` | Scroll the page, or bring one element into view |
| `vibium drag <from> <to>` | Drag one element onto another |
| `vibium upload <sel> <file>` | Set files on a file input |
| `vibium text [sel]` / `vibium html [sel]` | Text or HTML of the page or one element |
| `vibium value <sel>` / `vibium attr <sel> <name>` | A field's value, an attribute |
| `vibium is visible\|enabled\|checked <sel>` | An element's state |
| `vibium count <sel>` | How many elements match |
| `vibium find <css>`, `vibium find text\|role\|label\|... <value>` | Find by selector or by what a person sees |
| `vibium eval <js>` | Run JavaScript and print the result |
| `vibium url` / `vibium title` | The current URL, the page title |
| `vibium wait <sel> [--state visible\|hidden]`, `vibium wait url\|text\|load\|fn ...` | Wait for an element, a URL, text, the page load, a JS condition |
| `vibium sleep <ms>` | Pause; the last resort |
| `vibium back` / `vibium forward` / `vibium reload` | History |
| `vibium screenshot -o <file>` | A screenshot |
| `vibium a11y-tree` | The accessibility tree |
| `vibium storage -o <file>`, `vibium storage restore <file>` | Save or restore cookies and storage |
| `vibium cookies` | Read, set or clear cookies |
| `vibium dialog` | Accept or dismiss an alert, confirm or prompt |
| `vibium mouse down\|move\|up\|click` | The mouse by hand |
| `vibium stop` | Stop the browser and its daemon |

`vibium <command> --help` gives each one's options.

## Ref lifecycle

Refs from `vibium map` are invalid once the page changes. Map again after:

- clicking a link or a button that navigates,
- submitting a form,
- dynamic content appearing (a dropdown, a modal, a LiveView patch).

## Finding elements: semantic first

Prefer `vibium find` by what a person sees: `text`, `label`, `role`,
`placeholder`, then `testid` (the app's `data-test` attributes). Fall back to a
CSS selector only when none of those names the element uniquely. A semantic
find survives markup changes that break a CSS path, and when it fails it tells
you something a person would notice too.

## Verifying an action: diff the map

After a click, a fill or a submit, run `vibium diff map` instead of reading
the whole page again. It lists what appeared (+) and disappeared (-) since the
last map: the flash appearing, the row added, the modal closing. An empty diff
after an action that should have changed the page is a finding, not a reason
to sleep and retry.

Waits: actions already wait for their element to be actionable. Wait
explicitly only for what an action does not cover (`vibium wait url` after a
redirect, `vibium wait text` for async content). `vibium sleep` is the last
resort.

## Phoenix LiveView patterns

### Logging in with phx.gen.auth

The login page has two forms; use the password one and scroll it into view
first:

```
vibium go http://localhost:4123/users/log-in
vibium scroll into-view "#login_form_password"
vibium fill "#login_form_password_email" qa@example.com
vibium fill "#user_password" "hello world!"
vibium click "#login_form_password button[name='user[remember_me]']"
vibium wait url /
```

The user must be confirmed first (`qa-tooling.md`, "Building data").

### Reuse a login instead of repeating it

Log in once, save the browser's state, and restore it in a later browser:

```
vibium storage -o tmp/qa-auth-state.json        # right after a good login
vibium storage restore tmp/qa-auth-state.json   # in a fresh browser
vibium go http://localhost:4123/<the page under test>
```

The file holds session cookies: keep it under a path `.gitignore` names (say
`tmp/`), never in a note, an issue or a commit, and delete it when your turn
ends. If the restored session lands on the login page, it has expired: log in
again and save again.

### Detecting a re-authentication

With a session already present the email field is read-only:

```
vibium eval "document.querySelector('#login_form_password_email')?.hasAttribute('readonly') ?? false"
```

If `true`, skip filling the email.

### Logging out

Phoenix's log-out link is sent as a DELETE by its JS: click it as usual.

```
vibium click "a[href='/users/log-out']"
```

### After a LiveView navigation

Wait for the new LiveView to be on the page before acting on it:

```
vibium click "a[href='/accounts']"
vibium wait "[data-phx-session]"
```

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| A click or fill hangs, then fails | The element is below the viewport | `vibium scroll into-view <sel>` first |
| The login submits and nothing happens | The magic-link form was filled (`#login_form_magic`) | Use the `#login_form_password` fields |
| "Invalid email or password" | The user is not confirmed | Confirm through a login token in the seed |
| A ref does nothing after navigating | Refs went stale on the page change | `vibium map` again |
| A wait name you know from Playwright is refused | It does not exist here | `vibium wait <sel>`, `vibium wait text`, `vibium wait url`, `vibium wait load`, `vibium wait fn`, or `vibium sleep` |
| `vibium drag` has no effect on a SortableJS-style list | The library takes its drop target from a stream of pointer moves, not a synthetic drag's two ends | Drive it by hand: `vibium mouse down` on the source, about 10 `vibium mouse move` steps along the path about 100ms apart, then `vibium mouse up` on the target. Two or three coarse steps silently fail to drop |
| A ref click on an action button silently does nothing, though a fresh map shows it | Ref targeting misfires on some controls | Click by a CSS selector on the element's own attribute (its `phx-click` value, a `data-` attribute) before deciding the action is broken |
| Another agent's page shows up | Two walks share the default session | Start with `--session <name>` or set `VIBIUM_SESSION` |
