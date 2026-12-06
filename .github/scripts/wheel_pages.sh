#!/bin/bash
# Writes the GitHub Pages site that lists the wheel store's wxPython wheels (the release WHEEL_RELEASE), one page per system:
#   wheels/<system>/index.html, with links to the assets and their sha256, for 'uv pip install --find-links'.
# A page lists every wxPython version built for its system; uv picks the one the installer pins and, of its builds, the newest.
# The wheels stay release assets; only the pages are published. Wheels are recognised by their build tag (1ubuntu24, 2el9, ...).
#
# Usage: wheel_pages.sh OUT_DIR
# Needs GH_TOKEN, GH_REPO and WHEEL_RELEASE, gh and jq.
set -euo pipefail
out="${1:?Usage: $0 OUT_DIR}"
mkdir -p "${out}/wheels"

release_id=$(gh api "repos/${GH_REPO}/releases/tags/${WHEEL_RELEASE}" --jq .id)
# One line per wheel: asset name, download URL, sha256.
gh api --paginate "repos/${GH_REPO}/releases/${release_id}/assets?per_page=100" --jq '
    .[] | select(.name | test("^[Ww][Xx][Pp]ython-[^-]+-[0-9]+[a-z0-9]+-cp[0-9]+-[^-]+-[^-]+\\.whl$"))
    | select(.digest != null)
    | [.name, .browser_download_url, (.digest | sub("^sha256:"; ""))] | @tsv' |
    while IFS=$'\t' read -r name url sha256; do
        system=$(sed -E 's/^[^-]+-[^-]+-[0-9]+([a-z0-9]+)-.*/\1/' <<<"${name}")
        mkdir -p "${out}/wheels/${system}"
        echo "<a href=\"${url}#sha256=${sha256}\">${name}</a><br>" >>"${out}/wheels/${system}/links"
    done

systems=()
for page in $(find "${out}/wheels" -name links -printf '%h\n' | sort); do
    {
        echo "<!DOCTYPE html><html><head><title>wxPython wheels for ${page##*/}</title></head><body>"
        sort -V "${page}/links"
        echo "</body></html>"
    } >"${page}/index.html"
    rm "${page}/links"
    systems+=("${page##*/}")
done

# An overview that links to all of them.
{
    echo "<!DOCTYPE html><html><head><title>psychopy_linux_installer wxPython wheels</title></head><body>"
    echo "<h1>wxPython wheels of psychopy_linux_installer</h1>"
    echo "<p>Use a page with <code>uv pip install --find-links &lt;page&gt; wxpython</code> or the installer's <code>--wxpython-wheel-index=&lt;page&gt;</code>.</p>"
    for system in "${systems[@]}"; do
        echo "<a href=\"wheels/${system}/\">${system}</a><br>"
    done
    echo "</body></html>"
} >"${out}/index.html"
echo "Wrote ${#systems[@]} wheel pages."
