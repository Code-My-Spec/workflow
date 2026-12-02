# Designing the UI

When a work asks for the project's look (its theme, colors, type, layout and
tone), settle each in turn, with concrete DaisyUI and Tailwind choices rather
than open-ended ones. Read `ui/daisyui.md` for components, the theme system and
semantic colors, and `ui/tailwind.md` for utilities, layout and breakpoints.

Take every choice the work's text or the project already makes. Where it leaves
one open, keep the theme's default and say so in your commit message, because
the reviewer must see which choices nobody made.

## 1. Theme

DaisyUI's built-in themes include `corporate`, `nord`, `dracula`, `winter`,
`cupcake`, `emerald`, `cyberpunk`, `valentine`, `garden`, `lofi`, `pastel`,
`wireframe`, `luxury`, `night`, `coffee`, `dim` and `sunset`. Use a built-in
theme, or a custom one with CSS variables under `[data-theme="my-brand"]` and
oklch color values.

## 2. Colors

- Custom theme: set the primary, secondary, accent and neutral roles with oklch
  values.
- Built-in theme: keep its palette or adjust single roles.

Use the semantic roles (`btn-primary`, `bg-base-100`) in templates, never raw
colors, so a theme change reaches every page.

## 3. Typography

- Scale: compact (1.125), default (1.25), spacious (1.333).
- Fonts: system fonts, Inter, or custom.

## 4. Layout

- Navigation: sidebar, top nav, or hybrid.
- Content width: narrow, medium, or wide.
- Page templates: list, form, detail, dashboard.

## 5. Tone

- Density: minimal or information-dense.
- Corners: `rounded-lg`, `rounded-sm`, or sharp.
- Shadows: none, subtle, or pronounced.
- Overall feel: professional, playful, or technical.
