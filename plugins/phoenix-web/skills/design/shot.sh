#!/bin/sh
# Screenshots one page of the running app at 390 and 1440 wide, in light and
# dark, in the agent-browser session already open:
#   sh shot.sh <url> <folder> <before|after> [email]
# With an email it signs the browser in as that user first, by the first
# skills/design/sign_in_path.exs among the project's plugins
# (CODEMYSPEC_PLUGINS), run at the project's root: it prints a path that signs
# the browser in when opened.
# Leaves <folder>/<name>-<light|dark>-<390|1440>.png, and prints the path the
# browser ended on and whether the page scrolls sideways at each one.
set -eu
url=$1 dir=$2 name=$3
mkdir -p "$dir"
if [ -n "${4:-}" ]; then
  script=
  old_ifs=$IFS; IFS=:
  for plugin in ${CODEMYSPEC_PLUGINS:-}; do
    [ -z "$script" ] && [ -f "$plugin/skills/design/sign_in_path.exs" ] && script="$plugin/skills/design/sign_in_path.exs"
  done
  IFS=$old_ifs
  [ -n "$script" ] || { echo "shot.sh: no plugin in CODEMYSPEC_PLUGINS has skills/design/sign_in_path.exs" >&2; exit 1; }
  path=$(mix run "$script" "$4" | grep '^/')
  agent-browser open "$(echo "$url" | sed -E 's#^(https?://[^/]+).*#\1#')$path" >/dev/null
  # The token's page asks to confirm: submit its form, and wait to be let in.
  agent-browser wait --fn "window.liveSocket && window.liveSocket.isConnected()" >/dev/null
  agent-browser eval "(f => f && f.requestSubmit())(document.querySelector('#login_form, #confirmation_form'))" >/dev/null
  agent-browser wait --fn "location.pathname !== '$(echo "$path" | sed 's/?.*//')'" >/dev/null
fi
for theme in light dark; do
  # The OS preference, and Phoenix's stored pick (phx:theme), so a theme the
  # user chose earlier does not win over the one asked for.
  agent-browser set media "$theme" >/dev/null
  agent-browser open "$url" >/dev/null
  agent-browser eval "localStorage.setItem('phx:theme', '$theme')" >/dev/null
  for width in 390 1440; do
    agent-browser set viewport "$width" 900 >/dev/null
    agent-browser open "$url" >/dev/null
    # A LiveView draws a placeholder until its socket connects; a page with none is ready on load.
    agent-browser wait --fn "!window.liveSocket || window.liveSocket.isConnected()" >/dev/null
    shot="$dir/$name-$theme-$width.png"
    agent-browser screenshot --full "$shot" >/dev/null
    echo "$shot $(agent-browser eval "location.pathname + ' sideways scroll: ' + (document.documentElement.scrollWidth > innerWidth)")"
  done
done
