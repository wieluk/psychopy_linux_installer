#!/bin/bash
# Builds the wxPython wheel the installer looks for on this system for its default Python version and attaches it to the installer's release;
# wheel_pages.sh then lists it on the system's wheel page.
# The installer builds it itself (--build-wxpython), so it is built exactly like a user's own source build and must load in a full PsychoPy installation.
#
# Usage: build_release_wheel.sh [OS_TAG]
#   OS_TAG replaces the tag the installer derives from /etc/os-release; rolling distributions such as Arch use it.
# Run from the repository root with GITHUB_TOKEN and GITHUB_REPOSITORY set; needs curl and jq.

os_tag="${1:-}"

# Sourcing defines the installer's functions and settings without running it.
# shellcheck source=SCRIPTDIR/../../psychopy_linux_installer
source ./psychopy_linux_installer
LOG_FILE=/dev/null
detect_os_version
os_tag="${os_tag:-${OS_VERSION}}"
PYTHON_VERSION="${DEFAULT_OPTS[PYTHON_VERSION]}"
WXPYTHON_VERSION=$(default_wxpython_version "${PYTHON_VERSION}")
# The build tag tells the systems' wheels apart in the release and names the page that lists them (wheel_page_name).
build_tag="1$(wheel_page_name "${os_tag}")"
abi=$(python_abi "${PYTHON_VERSION}")
release_tag="v${SCRIPT_VERSION}"
api="https://api.github.com/repos/${GITHUB_REPOSITORY}/releases/tags/${release_tag}"
work_dir=$(mktemp -d)
install_dir="${work_dir}/install"

echo "Wheel for ${os_tag}, Python ${PYTHON_VERSION}, wxPython ${WXPYTHON_VERSION}, build tag ${build_tag}"

# A re-run of the release workflow finds the wheels its first run already uploaded.
existing=$(curl -sSf -H "Authorization: token ${GITHUB_TOKEN}" "${api}" | jq -r '.assets[].name' |
    grep -iE "^wxpython-${WXPYTHON_VERSION//./\\.}-${build_tag}-${abi}-" | head -n1)
if [ -n "${existing}" ]; then
    echo "::notice title=Skipped::${existing} is already in ${release_tag}"
    exit 0
fi

bash ./psychopy_linux_installer --non-interactive --force-overwrite --build-wxpython --log-level=debug \
    --python-version="${PYTHON_VERSION}" --install-dir="${install_dir}" --venv-name=build --desktop-shortcuts=none --disable-path
status=$?

# build_wxpython keeps the wheel it built in the install directory's per-OS cache.
built=$(find "${install_dir}/.uv/wxpython-wheels" -name '*.whl' -print -quit 2>/dev/null)
if [ -z "${built}" ]; then
    echo "::error title=Build failed::${wheel}: the installer built no wxPython wheel"
    exit 1
fi

# Desktop users need every module (html2, media, glcanvas) and the WebView backend for the Pavlovia login; a build that left one out is not released.
PSYCHOPY_DIR="${install_dir}/build" UV_INSTALL_DIR="${install_dir}/.uv"
if ! wxpython_loads; then
    echo "::error title=Build failed::${wheel} was built but wxPython does not load"
    exit 1
fi
if ! "${PSYCHOPY_DIR}/.venv/bin/python" -c 'import wx.html2 as h; raise SystemExit(0 if h.WebView.IsBackendAvailable(h.WebViewBackendDefault) else 1)'; then
    echo "::error title=Build failed::${wheel} has no WebView backend; WebKitGTK's development files were probably missing"
    exit 1
fi

# 'wheel tags' adds the build tag to the file name and to the WHEEL metadata inside, so both stay consistent.
mkdir -p "${work_dir}/release"
if ! wheel=$("${UV_INSTALL_DIR}/uv" tool run --from wheel wheel tags --build "${build_tag}" "${built}") ||
    ! mv "$(dirname "${built}")/${wheel}" "${work_dir}/release/${wheel}"; then
    echo "::error title=Build failed::could not add the build tag ${build_tag} to $(basename "${built}")"
    exit 1
fi
if ! release_id=$(curl -sSf -H "Authorization: token ${GITHUB_TOKEN}" "${api}" | jq -r .id) ||
    ! curl -sSf -o /dev/null -H "Authorization: token ${GITHUB_TOKEN}" -H "Content-Type: application/octet-stream" \
        --data-binary @"${work_dir}/release/${wheel}" \
        "https://uploads.github.com/repos/${GITHUB_REPOSITORY}/releases/${release_id}/assets?name=${wheel}"; then
    echo "::error title=Upload failed::${wheel}"
    exit 1
fi

# A working wheel is uploaded even if a later installer step, such as installing PsychoPy, failed; the job still fails to show that.
if [ "${status}" -ne 0 ]; then
    echo "::error title=Installer failed::${wheel} was built and uploaded, but the installer exited with ${status}"
    exit "${status}"
fi
echo "::notice title=Built::${wheel}"
