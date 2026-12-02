#!/bin/sh
# Prints every LiveView page due a design pass: the last commit that touched
# its file has no `Design-Pass:` trailer naming it. Run at the project's root.
grep -rlE '^  use [A-Za-z_.]+, :live_view' lib --include='*.ex' | sort | while read -r page; do
  git log -1 --format=%B -- "$page" | grep -qxF "Design-Pass: $page" || echo "$page"
done
