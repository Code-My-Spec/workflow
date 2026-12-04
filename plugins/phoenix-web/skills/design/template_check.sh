#!/bin/sh
# Reads a page's template and finds any colour, radius, shadow or font set in
# the page itself, instead of by the design system's tokens and components:
#   sh template_check.sh <page file> [<page file> ...]
# Prints file:line: what it found, one per line, and exits 1 when it found any.
set -u
colours='slate|gray|grey|zinc|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose|black|white'
utilities='bg|text|border|ring|outline|fill|stroke|from|via|to|divide|placeholder|accent|caret|decoration|shadow'
found=0
report() {
  # $1 file, $2 what, $3 extended regex
  if out=$(grep -nE "$3" "$1"); then
    printf '%s\n' "$out" | sed "s#^#$1:#; s#\$#   <- $2#"
    found=1
  fi
}
for file in "$@"; do
  [ -f "$file" ] || { echo "$file: no such file"; found=1; continue; }
  report "$file" "colour by palette" "(^|[[:space:]\"'{])($utilities)-($colours)(-[0-9]{2,3})?(/[0-9]+)?([[:space:]\"'}]|$)"
  report "$file" "arbitrary value" "(^|[[:space:]\"'{])($utilities|rounded|font)-\\["
  report "$file" "hex colour" "(class|style)=[^>]*#[0-9a-fA-F]{3,8}([^0-9a-zA-Z_-]|$)"
  report "$file" "colour function" "(rgb|rgba|hsl|hsla|oklch|oklab)\\("
  # rounded-box, rounded-field and rounded-selector are the radius tokens' own classes.
  report "$file" "radius" "(^|[[:space:]\"'{])rounded(-(t|b|l|r|s|e|tl|tr|bl|br|ss|se|es|ee))?(-(none|xs|sm|md|lg|xl|2xl|3xl|4xl|full|[0-9]+))?([[:space:]\"'}]|$)"
  report "$file" "shadow" "(^|[[:space:]\"'{])shadow(-(sm|md|lg|xl|2xl|inner|none))?([[:space:]\"'}]|$)"
  report "$file" "font family" "(^|[[:space:]\"'{])font-(sans|serif|mono)([[:space:]\"'}]|$)"
  report "$file" "inline style" "style=[^>]*(color|background|border-radius|box-shadow|font-family|font:)"
done
exit "$found"
