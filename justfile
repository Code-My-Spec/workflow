# The loop analyses this project by running `just <recipe> <dir>`, in whatever
# directory the work names as its project; it does not know mix or exunit.

export MIX_ENV := "test"

# The plugins a package carries, and the ones a project runs with when neither
# its config.json nor its server names any (a Phoenix project's).
plugins := "core hosting elixir phoenix-web phoenix-contexts ash rust dioxus"
default_plugins := "core hosting elixir phoenix-web phoenix-contexts"

# Make a new copy of this project runnable, once, after the loop makes it.
copy-setup:
    mix deps.get

# Take down what this copy made for itself, before the loop removes it: this
# project makes nothing outside its own directory, so there is nothing to take down.
copy-teardown:

run dir:
    mix test

certify dir:
    mix compile --warnings-as-errors
    mix test

# Build the prod release and its Homebrew tarball (on an Apple silicon Mac), then
# print the tarball's path and sha256 for packaging/codemyspec.rb. `app` is
# the CodeMySpec app's repository: its plugins (core, hosting, elixir, phoenix-web, phoenix-contexts, ash, rust, dioxus) and its interview skill go
# into the release as the default plugin and instructions that `workflow init` writes.
package app="":
    @test -n "{{app}}" || { echo "just package: give the app repository's path: just package <path>" >&2; exit 1; }
    @test -d "{{app}}" || { echo "just package: the app repository {{app}} does not exist" >&2; exit 1; }
    @for p in {{plugins}}; do test -f "{{app}}/plugins/$p/.claude-plugin/plugin.json" || { echo "just package: {{app}} has no plugin plugins/$p (with .claude-plugin/plugin.json)" >&2; exit 1; }; done
    @test -f "{{app}}/plugins/claude/directory/skills/interview/SKILL.md" || { echo "just package: {{app}} has no instructions file plugins/claude/directory/skills/interview/SKILL.md" >&2; exit 1; }
    @# The tarball is public: personal paths, emails (but example.com and its subdomains, yourdomain placeholders and Resend's public resend.dev test addresses; kamal-proxy's own /home/kamal-proxy on a server) and key-shaped values in what it would carry stop the build, each named by file and line.
    @found=$(grep -rnoIE -e '/(Users|Volumes|home)/[^ )`"]*' -e '~/(Documents|Desktop|Downloads|github|Projects|src|code|dev)/[^ )`"]*' -e '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' -e '(sk-[A-Za-z0-9]{16,}|sk_(live|test)_[A-Za-z0-9]+|ghp_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|xox[abp]-[A-Za-z0-9-]+|whsec_[A-Za-z0-9+/=]{8,}|-----BEGIN [A-Z ]*PRIVATE KEY)' "{{app}}/plugins/core" "{{app}}/plugins/hosting" "{{app}}/plugins/elixir" "{{app}}/plugins/phoenix-web" "{{app}}/plugins/phoenix-contexts" "{{app}}/plugins/ash" "{{app}}/plugins/rust" "{{app}}/plugins/dioxus" "{{app}}/plugins/claude/directory/skills/interview/SKILL.md" | grep -vE '@(([A-Za-z0-9-]+\.)*example\.(com|org|net)|yourdomain\.[a-z]+|resend\.dev)$' | grep -vE ':/home/kamal-proxy/'); if [ -n "$found" ]; then echo "just package: these would ship in the public tarball; clean them in the app repository, then build again:" >&2; echo "$found" >&2; exit 1; fi
    MIX_ENV=prod mix deps.get
    # A release built here before leaves its own version of each library behind,
    # and `--overwrite` keeps them: 3.0.66 shipped five copies of the loop.
    rm -rf _build/prod/rel/workflow
    MIX_ENV=prod mix release --overwrite
    rm -rf _build/prod/rel/workflow/plugin _build/prod/rel/workflow/plugins _build/prod/rel/workflow/instructions.md
    mkdir -p _build/prod/rel/workflow/plugins
    for p in {{plugins}}; do cp -R "{{app}}/plugins/$p" _build/prod/rel/workflow/plugins/$p; done
    printf '%s\n' {{default_plugins}} > _build/prod/rel/workflow/plugins/default
    cp "{{app}}/plugins/claude/directory/skills/interview/SKILL.md" _build/prod/rel/workflow/instructions.md
    tar -C _build/prod/rel/workflow -czf _build/codemyspec-darwin-arm64.tar.gz .
    @echo "tarball: $PWD/_build/codemyspec-darwin-arm64.tar.gz"
    @shasum -a 256 _build/codemyspec-darwin-arm64.tar.gz | cut -d ' ' -f 1 | sed 's/^/sha256: /'

# Publish the commit tagged v<version> as the brew release: package it with `app`,
# upload the tarball as GitHub release v<version>, and write the formula, filled in
# from packaging/codemyspec.rb, to Code-My-Spec/homebrew-tap. It never tags.
release version app:
    #!/usr/bin/env bash
    set -euo pipefail
    version="{{version}}"
    tag="v$version"
    repo="Code-My-Spec/workflow"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "just release: version $version is not N.N.N (for example 3.0.4)" >&2; exit 1; }
    tags=$(git tag --points-at HEAD 2>/dev/null || true)
    grep -qx "$tag" <<<"$tags" || { echo "just release: HEAD is not tagged $tag; check out the commit tagged $tag (release never tags)" >&2; exit 1; }
    if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then echo "just release: release $tag already exists in $repo" >&2; exit 1; fi
    out=$(just --justfile "{{justfile()}}" --working-directory "$PWD" package "{{app}}")
    echo "$out"
    tarball=$(sed -n 's/^tarball: //p' <<<"$out")
    sha=$(sed -n 's/^sha256: //p' <<<"$out")
    [ -n "$tarball" ] && [ -n "$sha" ] || { echo "just release: just package printed no tarball or sha256" >&2; exit 1; }
    gh release create "$tag" "$tarball" --repo "$repo" --title "$tag" --notes "codemyspec $version for macOS on Apple silicon"
    url="https://github.com/$repo/releases/download/$tag/codemyspec-darwin-arm64.tar.gz"
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    # The plugin and instructions also go to the `dist` branch, tagged dist-v<version>:
    # a Claude Code cloud session can clone but cannot download a release's tarball.
    just --justfile "{{justfile()}}" --working-directory "$PWD" dist "$version" "$tarball"
    # The Linux build for cloud sessions: built by Actions, pushed as tag dist-linux-x64-v<version>.
    gh workflow run dist-linux.yml --repo "$repo" -f version="$version"
    git clone -q https://github.com/Code-My-Spec/homebrew-tap.git "$tmp/tap"
    mkdir -p "$tmp/tap/Formula"
    sed -e "s|__URL__|$url|" -e "s|__SHA256__|$sha|" "{{justfile_directory()}}/packaging/codemyspec.rb" > "$tmp/tap/Formula/codemyspec.rb"
    git -C "$tmp/tap" add Formula/codemyspec.rb
    git -C "$tmp/tap" rm -q --ignore-unmatch Formula/codemyspec-loop.rb
    if git -C "$tmp/tap" diff --cached --quiet; then echo "just release: the tap's formula is already $version; nothing to push"; exit 0; fi
    git -C "$tmp/tap" commit -q -m "codemyspec $version"
    git -C "$tmp/tap" push -q


# Push the tarball's plugin and instructions to the `dist` branch as tag dist-v<version>.
dist version tarball:
    #!/usr/bin/env bash
    set -euo pipefail
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    git init -q -b dist "$tmp/dist"
    tar -xzf "{{tarball}}" -C "$tmp/dist" ./plugins ./instructions.md
    git -C "$tmp/dist" add -A
    git -C "$tmp/dist" -c user.name="$(git config user.name)" -c user.email="$(git config user.email)" commit -q -m "codemyspec {{version}}: plugins and instructions"
    git -C "$tmp/dist" tag "dist-v{{version}}"
    git -C "$tmp/dist" push -q --force https://github.com/Code-My-Spec/workflow.git dist "dist-v{{version}}"
