# Forms

A form over an Ash action is an `AshPhoenix.Form`. It takes its fields, its
validations and its errors from the action, so the page repeats none of them.

```elixir
def mount(_params, _session, socket) do
  form = MyApp.Tasks.form_to_create_task(actor: socket.assigns.current_user)
  {:ok, assign(socket, form: to_form(form))}
end

def handle_event("validate", %{"form" => params}, socket) do
  form = AshPhoenix.Form.validate(socket.assigns.form, params)
  {:noreply, assign(socket, form: form)}
end

def handle_event("save", %{"form" => params}, socket) do
  case AshPhoenix.Form.submit(socket.assigns.form, params: params) do
    {:ok, task} ->
      {:noreply, socket |> put_flash(:info, "Saved") |> push_navigate(to: ~p"/tasks/#{task}")}

    {:error, form} ->
      {:noreply, assign(socket, form: form)}
  end
end
```

- `form_to_<name>` exists for each `define` on a domain that has `extensions: [AshPhoenix]`. For an update, give it the record: `MyApp.Tasks.form_to_complete_task(task, actor: user)`.
- Without the extension: `AshPhoenix.Form.for_create(MyApp.Tasks.Task, :create, actor: user)`.
- The template is an ordinary `<.form for={@form} phx-change="validate" phx-submit="save">` with `<.input field={@form[:title]} />`. The HEEx and component rules are the web skill's.
- An error message is the action's own. To change its words, change the validation's `message:`, never the template.
- Never build a changeset in the page and never call `Ash.create` from an event handler: submit the form.
