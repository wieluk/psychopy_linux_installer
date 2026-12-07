#!/bin/bash
# Keeps this system's wxPython wheel for one Python in the wheel store, the release WHEEL_RELEASE that wheel_pages.sh lists.
# A wheel already there is installed and checked on the system as it is today and kept if it still works. A missing or broken one
# is built by the installer itself (--build-wxpython), exactly like a user's own source build, and uploaded with the next build
# number, which uv prefers; the one it replaces is deleted. Wheels of other wxPython versions stay, for users who pin them.
#
# Only the installer's default Python is required: its failure fails the job and so the release. Another Python's failure is a
# warning, counted in a .failed marker with the installer's checksum; after two in a row (a network glitch rarely repeats), later
# runs don't build it again until the installer changes.
#
# Usage: update_wheel.sh [OS_TAG]   (OS_TAG overrides /etc/os-release, for rolling distros such as Arch)
# Run from the repository root with GITHUB_TOKEN, GITHUB_REPOSITORY and WHEEL_RELEASE set; needs curl and jq.
# WHEEL_PYTHON picks the Python (default: the installer's), WHEEL_PSYCHOPY a PsychoPy that supports it (default: latest).

os_tag="${1:-}"
python="${WHEEL_PYTHON:-}"

# shellcheck source=SCRIPTDIR/../../psychopy_linux_installer
source ./psychopy_linux_installer
LOG_FILE=/dev/null
detect_os_version
os_tag="${os_tag:-${OS_VERSION}}"
PYTHON_VERSION="${python:-${DEFAULT_OPTS[PYTHON_VERSION]}}"
WXPYTHON_VERSION=$(default_wxpython_version "${PYTHON_VERSION}")
system=$(wheel_page_name "${os_tag}")
abi=$(python_abi "${PYTHON_VERSION}")
required=false
[ "${PYTHON_VERSION}" = "${DEFAULT_OPTS[PYTHON_VERSION]}" ] && required=true
marker="wxpython-${WXPYTHON_VERSION}-${system}-${abi}.failed"
installer_sha=$(sha256sum psychopy_linux_installer | cut -d' ' -f1)
api="https://api.github.com/repos/${GITHUB_REPOSITORY}"
auth=(-H "Authorization: token ${GITHUB_TOKEN}")
download_dir=$(mktemp -d)

echo "Wheel for ${os_tag}, Python ${PYTHON_VERSION}, wxPython ${WXPYTHON_VERSION} ($(${required} && echo required || echo optional))"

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
assets=$(store_assets)

# This wxPython, Python and system's wheels in the store, newest build first: build number, name, asset id, URL.
mapfile -t stored < <(jq -r \
    --arg re "^wxpython-${WXPYTHON_VERSION//./\\.}-(?<build>[0-9]+)${system}-${abi}-" \
    '(.name | ascii_downcase | capture($re)) as $m | [$m.build, .name, .id, .browser_download_url] | @tsv' <<<"${assets}" |
    sort -rn)
IFS=$'\t' read -r stored_build stored_name _ stored_url <<<"${stored[0]:-}"
IFS=$'\t' read -r marker_id marker_url < <(jq -r --arg name "${marker}" 'select(.name == $name) | [.id, .browser_download_url] | @tsv' <<<"${assets}")
# Failures in a row with this installer, from the marker's "CHECKSUM COUNT".
failures=0
if [ -n "${marker_url}" ]; then
    read -r marker_sha marker_count < <(curl -sSfL "${marker_url}" 2>/dev/null)
    [ "${marker_sha}" = "${installer_sha}" ] && [[ "${marker_count}" =~ ^[0-9]+$ ]] && failures="${marker_count}"
fi

upload() {
    curl -sSf -o /dev/null "${auth[@]}" -H "Content-Type: application/octet-stream" --data-binary @"${1}" \
        "https://uploads.github.com/repos/${GITHUB_REPOSITORY}/releases/${release_id}/assets?name=$(basename "${1}")"
}

delete_asset() {
    curl -sSf -X DELETE "${auth[@]}" "${api}/releases/assets/${1}"
}

# A required wheel fails the job; another counts the failure in the marker.
fail() {
    local title="${1}" message="${2}"
    if ${required}; then
        echo "::error title=${title}::${message}"
        exit 1
    fi
    failures=$((failures + 1))
    if ((failures >= 2)); then
        echo "::warning title=${title}::${message}; failed twice in a row, so not built again until the installer changes"
    else
        echo "::warning title=${title}::${message}; tried again on the next run"
    fi
    [ -n "${marker_id}" ] && delete_asset "${marker_id}"
    echo "${installer_sha} ${failures}" >"${download_dir}/${marker}"
    upload "${download_dir}/${marker}" || echo "::warning title=Upload failed::${marker}"
    exit 0
}

# The installer's exit status once the wheel itself is fine: only a required wheel's job fails for it.
finish() {
    local status="${1}" message="${2}"
    [ "${status}" -eq 0 ] && exit 0
    if ${required}; then
        echo "::error title=Installer failed::${message}, but the installer exited with ${status}"
        exit "${status}"
    fi
    echo "::warning title=Installer failed::${message}, but the installer exited with ${status}"
    exit 0
}

# Into a new folder each time, so neither run reuses the other's wheel.
run_installer() {
    install_dir="$(mktemp -d)/install"
    PSYCHOPY_DIR="${install_dir}/build" UV_INSTALL_DIR="${install_dir}/.uv"
    bash ./psychopy_linux_installer --non-interactive --force-overwrite --log-level=debug "${@}" \
        --python-version="${PYTHON_VERSION}" ${WHEEL_PSYCHOPY:+--psychopy-version="${WHEEL_PSYCHOPY}"} --install-dir="${install_dir}" --venv-name=build --desktop-shortcuts=none --disable-path
}

# What the installer built when no wheel worked: its own builds have no build tag, unlike the store's wheels it keeps a copy of.
built_wheel() {
    local wheel parts
    for wheel in "${UV_INSTALL_DIR}"/wxpython-wheels/*/*.whl; do
        IFS=- read -ra parts <<<"$(basename "${wheel}" .whl)"
        [ -f "${wheel}" ] && [ "${#parts[@]}" -eq 5 ] && { echo "${wheel}"; return; }
    done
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
        finish "${status}" "${stored_name} still works"
    fi
    echo "::warning title=Rebuilding::${stored_name} no longer works on ${os_tag}"
fi

if [ -z "$(built_wheel)" ] && ((failures >= 2)); then
    echo "::notice title=Skipped::building wxPython ${WXPYTHON_VERSION} for Python ${PYTHON_VERSION} failed twice with this installer; delete ${marker} from ${WHEEL_RELEASE} to retry"
    exit 0
fi

# The check above may already have built it, after the stored wheel failed.
if [ -z "$(built_wheel)" ]; then
    run_installer --build-wxpython
    status=$?
fi
built=$(built_wheel)
[ -n "${built}" ] || fail "Build failed" "the installer built no wxPython wheel for ${os_tag}"
wxpython_works || fail "Build failed" "the wheel for ${os_tag} was built but wxPython does not load or has no WebView backend; WebKitGTK's development files were probably missing"

# 'wheel tags' writes a copy with the build tag in both the file name and its WHEEL metadata.
build_tag="$((${stored_build:-0} + 1))${system}"
wheel=$(uv tool run --from wheel wheel tags --build "${build_tag}" "${built}") ||
    fail "Build failed" "could not add the build tag ${build_tag} to $(basename "${built}")"
upload "$(dirname "${built}")/${wheel}" || { echo "::error title=Upload failed::${wheel}"; exit 1; }
for line in "${stored[@]}"; do
    IFS=$'\t' read -r _ name id _ <<<"${line}"
    delete_asset "${id}" && echo "Replaced ${name}"
done
[ -n "${marker_id}" ] && delete_asset "${marker_id}" && echo "Removed ${marker}"

# A working wheel is uploaded even if a later step such as installing PsychoPy failed; a required one's job still fails to show that.
echo "::notice title=Built::${wheel}"
finish "${status}" "${wheel} was built and uploaded"
