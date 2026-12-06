#!/bin/bash
# Writes the GitHub Pages site that lists every release's wxPython wheels, one page per release and system:
#   wheels/<release tag>/<system>/index.html, with links to the release assets and their sha256, for 'uv pip install --find-links',
#   and wheels/latest/<system>/ with the newest of them.
# The wheels stay release assets; only the pages are published. Wheels are recognised by their build tag (1ubuntu24, 1el9, ...).
#
# Usage: wheel_pages.sh OUT_DIR
# Needs GH_TOKEN and GH_REPO, gh and jq.
set -euo pipefail
out="${1:?Usage: $0 OUT_DIR}"
mkdir -p "${out}/wheels"

# One line per wheel: release tag, asset name, download URL, sha256.
# shellcheck disable=SC2016  # $tag is jq's
gh api --paginate "repos/${GH_REPO}/releases?per_page=100" --jq '
    .[] | select(.draft | not) | .tag_name as $tag | .assets[]
    | select(.name | test("^[Ww][Xx][Pp]ython-[^-]+-1[a-z0-9]+-cp[0-9]+-[^-]+-[^-]+\\.whl$"))
    | select(.digest != null)
    | [$tag, .name, .browser_download_url, (.digest | sub("^sha256:"; ""))] | @tsv' |
    while IFS=$'\t' read -r tag name url sha256; do
        system=$(sed -E 's/^[^-]+-[^-]+-1([a-z0-9]+)-.*/\1/' <<<"${name}")
        page="${out}/wheels/${tag}/${system}"
        mkdir -p "${page}"
        echo "<a href=\"${url}#sha256=${sha256}\">${name}</a><br>" >>"${page}/links"
    done

# Each system's page; wheels/latest/<system> copies its newest release's page, so links to it never go stale.
latest=() all=()
for page in $(find "${out}/wheels" -name links -printf '%h\n' | sort -rV); do
    {
        echo "<!DOCTYPE html><html><head><title>${page#"${out}/"}</title></head><body>"
        cat "${page}/links"
        echo "</body></html>"
    } >"${page}/index.html"
    rm "${page}/links"
    all+=("${page#"${out}/"}")
    system="${page##*/}"
    if [ ! -d "${out}/wheels/latest/${system}" ]; then
        mkdir -p "${out}/wheels/latest/${system}"
        cp "${page}/index.html" "${out}/wheels/latest/${system}/"
        latest+=("wheels/latest/${system}")
    fi
done

# An overview that links to all of them.
{
    echo "<!DOCTYPE html><html><head><title>psychopy_linux_installer wxPython wheels</title></head><body>"
    echo "<h1>wxPython wheels of psychopy_linux_installer</h1>"
    echo "<p>Use a page with <code>uv pip install --find-links &lt;page&gt; wxpython</code> or the installer's <code>--wxpython-wheel-index=&lt;page&gt;</code>.</p>"
    echo "<h2>Newest wheel per system</h2>"
    for page in "${latest[@]}"; do
        echo "<a href=\"${page}/\">${page#wheels/}</a><br>"
    done
    echo "<h2>All releases</h2>"
    for page in "${all[@]}"; do
        echo "<a href=\"${page}/\">${page#wheels/}</a><br>"
    done
    echo "</body></html>"
} >"${out}/index.html"
echo "Wrote $(find "${out}/wheels" -name index.html | wc -l) wheel pages."
