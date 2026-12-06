#!/bin/bash
# Keeps this system's wxPython wheel for the default Python in the wheel store, the release WHEEL_RELEASE that wheel_pages.sh lists.
# A wheel already there is installed and checked on the system as it is today and kept if it still works. A missing or broken one
# is built by the installer itself (--build-wxpython), exactly like a user's own source build, and uploaded with the next build
# number, which uv prefers; the one it replaces is deleted. Wheels of other wxPython versions stay, for users who pin them.
#
# Usage: update_wheel.sh [OS_TAG]   (OS_TAG overrides /etc/os-release, for rolling distros such as Arch)
# Run from the repository root with GITHUB_TOKEN, GITHUB_REPOSITORY and WHEEL_RELEASE set; needs curl and jq.

os_tag="${1:-}"

# shellcheck source=SCRIPTDIR/../../psychopy_linux_installer
source ./psychopy_linux_installer
LOG_FILE=/dev/null
detect_os_version
os_tag="${os_tag:-${OS_VERSION}}"
PYTHON_VERSION="${DEFAULT_OPTS[PYTHON_VERSION]}"
WXPYTHON_VERSION=$(default_wxpython_version "${PYTHON_VERSION}")
system=$(wheel_page_name "${os_tag}")
api="https://api.github.com/repos/${GITHUB_REPOSITORY}"
auth=(-H "Authorization: token ${GITHUB_TOKEN}")
download_dir=$(mktemp -d)

echo "Wheel for ${os_tag}, Python ${PYTHON_VERSION}, wxPython ${WXPYTHON_VERSION}"

release_id=$(curl -sSf "${auth[@]}" "${api}/releases/tags/${WHEEL_RELEASE}" | jq -r '.id // empty')
[ -n "${release_id}" ] || { echo "::error title=No wheel store::release ${WHEEL_RELEASE} not found"; exit 1; }
# Every asset of the store, page by page.
store_assets() {
    local page=1 assets
    while true; do
        # A failed request ends the list too.
        assets=$(curl -sSf "${auth[@]}" "${api}/releases/${release_id}/assets?per_page=100&page=${page}") || break
        [ "$(jq length <<<"${assets}")" -gt 0 ] || break
        jq -c '.[]' <<<"${assets}"
        page=$((page + 1))
    done
}

# This wxPython, Python and system's wheels in the store, newest build first: build number, name, asset id, URL.
mapfile -t stored < <(store_assets | jq -r \
    --arg re "^wxpython-${WXPYTHON_VERSION//./\\.}-(?<build>[0-9]+)${system}-$(python_abi "${PYTHON_VERSION}")-" \
    '(.name | ascii_downcase | capture($re)) as $m | [$m.build, .name, .id, .browser_download_url] | @tsv' |
    sort -rn)
IFS=$'\t' read -r stored_build stored_name _ stored_url <<<"${stored[0]:-}"

# Into a new folder each time, so neither run reuses the other's wheel.
run_installer() {
    install_dir="$(mktemp -d)/install"
    PSYCHOPY_DIR="${install_dir}/build" UV_INSTALL_DIR="${install_dir}/.uv"
    bash ./psychopy_linux_installer --non-interactive --force-overwrite --log-level=debug "${@}" \
        --python-version="${PYTHON_VERSION}" --install-dir="${install_dir}" --venv-name=build --desktop-shortcuts=none --disable-path
}

# What the installer built when no wheel worked.
built_wheel() {
    find "${UV_INSTALL_DIR}/wxpython-wheels" -name '*.whl' -print -quit 2>/dev/null
}

# Unlike the installer, which only warns, a stored wheel must have every module and the WebView for the Pavlovia login.
wxpython_works() {
    wxpython_loads &&
        venv_python -c 'import wx.html2 as h; raise SystemExit(0 if h.WebView.IsBackendAvailable(h.WebViewBackendDefault) else 1)'
}

# The build tag of the installed wxPython, e.g. 1ubuntu26, from its WHEEL metadata.
installed_build_tag() {
    find "${PSYCHOPY_DIR}/.venv" -ipath '*/wxpython-*.dist-info/WHEEL' -exec sed -n 's/^Build: *//p' {} + 2>/dev/null | head -n1
}

if [ -n "${stored_name}" ]; then
    echo "Checking ${stored_name} on this system"
    curl -sSfL -o "${download_dir}/${stored_name}" "${stored_url}" ||
        { echo "::error title=Download failed::${stored_url}"; exit 1; }
    run_installer --wxpython-wheel-index="${download_dir}"
    status=$?
    if [ -z "$(built_wheel)" ] && [ "$(installed_build_tag)" = "${stored_build}${system}" ] && wxpython_works; then
        echo "::notice title=Still works::${stored_name}"
        [ "${status}" -ne 0 ] && echo "::error title=Installer failed::the installer exited with ${status}"
        exit "${status}"
    fi
    echo "::warning title=Rebuilding::${stored_name} no longer works on ${os_tag}"
fi

# The check above may already have built it, after the stored wheel failed.
if [ -z "$(built_wheel)" ]; then
    run_installer --build-wxpython
    status=$?
fi
built=$(built_wheel)
if [ -z "${built}" ]; then
    echo "::error title=Build failed::the installer built no wxPython wheel for ${os_tag}"
    exit 1
fi
if ! wxpython_works; then
    echo "::error title=Build failed::the wheel for ${os_tag} was built but wxPython does not load or has no WebView backend; WebKitGTK's development files were probably missing"
    exit 1
fi

# 'wheel tags' writes a copy with the build tag in both the file name and its WHEEL metadata.
build_tag="$((${stored_build:-0} + 1))${system}"
if ! wheel=$(uv tool run --from wheel wheel tags --build "${build_tag}" "${built}"); then
    echo "::error title=Build failed::could not add the build tag ${build_tag} to $(basename "${built}")"
    exit 1
fi
if ! curl -sSf -o /dev/null "${auth[@]}" -H "Content-Type: application/octet-stream" --data-binary @"$(dirname "${built}")/${wheel}" \
    "https://uploads.github.com/repos/${GITHUB_REPOSITORY}/releases/${release_id}/assets?name=${wheel}"; then
    echo "::error title=Upload failed::${wheel}"
    exit 1
fi
for line in "${stored[@]}"; do
    IFS=$'\t' read -r _ name id _ <<<"${line}"
    curl -sSf -X DELETE "${auth[@]}" "${api}/releases/assets/${id}" && echo "Replaced ${name}"
done

# A working wheel is uploaded even if a later step such as installing PsychoPy failed; the job still fails to show that.
if [ "${status}" -ne 0 ]; then
    echo "::error title=Installer failed::${wheel} was built and uploaded, but the installer exited with ${status}"
    exit "${status}"
fi
echo "::notice title=Built::${wheel}"
