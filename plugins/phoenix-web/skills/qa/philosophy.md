# Test through the real surface

A test shows a criterion is met only if it does what a person using the app
does and looks where they look. A test that reaches past the page to the
database can pass for the wrong reason, and an agent writing the code will find
that reason.

## Three rules

1. **Act through the real surface.** Drive a LiveView with `Phoenix.LiveViewTest` (`live/2`, `form/3` with `render_submit/1`, `element/3` with `render_click/1`) and a controller with `Phoenix.ConnTest`, because calling a context function to make something happen skips the code the person goes through.
2. **Observe through the real surface.** Assert on the rendered page (`render/1`, `has_element?/2`) or the response (`json_response/2`, `redirected_to/2`), never on a `Repo` read, because a row in the database is not proof the person sees it.
3. **Set up through the real surface when you can.** Use a fixture or context function only for state the person would not make on this page (a user, an account), because seeding the very state the criterion is about tests nothing.

Frame the one action under test as a person doing one thing: "the owner saves
a task with no title". If it cannot be framed that way, it belongs in a unit
test.

## Observe, don't query

```elixir
# Wrong: proves a row changed, not that the person sees it.
assert Tasks.get_task!(task.id).done

# Right: reload the page and look.
{:ok, view, _html} = live(conn, ~p"/tasks")
assert has_element?(view, "[data-test='task-#{task.id}'][data-done]")
```

Prefer `data-test` selectors over classes or ids, because they exist for tests
and do not change with the styling.

## Anchor every refute

When a test is mostly `refute html =~ "..."`, assert one thing that should be
there too, because an empty page passes every refute.

```elixir
assert html =~ "Your tasks"
refute html =~ "Someone else's task"
```

## A shortcut is a debt

Seeding the output of an earlier step to test a later decision makes the test
pass even if the earlier step never runs. Take the shortcut only when another
test covers that earlier step end to end, and say so in a comment beside it.
