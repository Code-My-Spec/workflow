---
name: phoenix-web-coder
description: Gives the coder and the reviewer the rules for a Phoenix page: LiveView, HEEx, function components, Tailwind and DaisyUI. Read it before writing or reviewing a LiveView, a template, a component or a route.
---

# Phoenix pages, for the coder

- A page is a LiveView or a controller. It holds what the person sees and does, and calls the app only through its public API, which your data skill names (a context, or an Ash domain). It never queries the database itself.
- Keep every `id`, `data-*` and `phx-` hook a test names, because tests and the app find them in the DOM.
- A pattern used twice becomes a function component in the core components file, with its attrs and slots declared.
- Style by the design system's tokens and components, never a colour, radius, shadow or font set in the page.

## Example

A criterion says the overview lists a person's projects. The LiveView's `mount`
asks the app for them, with the signed-in user, and assigns a stream; the
template renders one row per project with a stable `id`. Nothing in the
LiveView builds a query.

## Beside this file

- `heex.md`: when writing a HEEx template.
- `liveview/patterns.md`: when writing LiveView callbacks, navigation, PubSub or async work.
- `liveview/core_components.md`: when writing or using a function component.
- `liveview/testing.md`: when testing a LiveView with `Phoenix.LiveViewTest`.
- `design_ui.md`: when a work sets the project's theme, colors, type, layout or tone.
- `ui/daisyui.md`: when using DaisyUI components or themes.
- `ui/tailwind.md`: when laying out a page with Tailwind utilities.

Forms are in your data skill, because a form is built from what holds the
record's rules.

Where the project's files and this one disagree, the project's files win.
