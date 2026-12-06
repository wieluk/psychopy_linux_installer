#!/bin/bash
# Builds this system's wxPython wheel for the default Python and attaches it to the release; wheel_pages.sh lists it.
# The installer itself builds it (--build-wxpython), so it is built exactly like a user's own source build.
#
# Usage: build_release_wheel.sh [OS_TAG]   (OS_TAG overrides /etc/os-release, for rolling distros such as Arch)
# Run from the repository root with GITHUB_TOKEN and GITHUB_REPOSITORY set; needs curl and jq.

os_tag="${1:-}"

# shellcheck source=SCRIPTDIR/../../psychopy_linux_installer
source ./psychopy_linux_installer
LOG_FILE=/dev/null
detect_os_version
os_tag="${os_tag:-${OS_VERSION}}"
PYTHON_VERSION="${DEFAULT_OPTS[PYTHON_VERSION]}"
WXPYTHON_VERSION=$(default_wxpython_version "${PYTHON_VERSION}")
# Tells the systems' wheels apart in the release and names their page.
build_tag="1$(wheel_page_name "${os_tag}")"
release_tag="v${SCRIPT_VERSION}"
# Not created yet, so the installer creates it like on a fresh system.
install_dir="$(mktemp -d)/install"

echo "Wheel for ${os_tag}, Python ${PYTHON_VERSION}, wxPython ${WXPYTHON_VERSION}, build tag ${build_tag}"

release=$(curl -sSf -H "Authorization: token ${GITHUB_TOKEN}" "https://api.github.com/repos/${GITHUB_REPOSITORY}/releases/tags/${release_tag}") ||
    { echo "::error title=No release::${release_tag} not found"; exit 1; }
# A re-run of the release workflow skips the wheels its first run uploaded.
existing=$(jq -r '.assets[].name' <<<"${release}" |
    grep -iE "^wxpython-${WXPYTHON_VERSION//./\\.}-${build_tag}-$(python_abi "${PYTHON_VERSION}")-" | head -n1)
if [ -n "${existing}" ]; then
    echo "::notice title=Skipped::${existing} is already in ${release_tag}"
    exit 0
fi

bash ./psychopy_linux_installer --non-interactive --force-overwrite --build-wxpython --log-level=debug \
    --python-version="${PYTHON_VERSION}" --install-dir="${install_dir}" --venv-name=build --desktop-shortcuts=none --disable-path
status=$?

built=$(find "${install_dir}/.uv/wxpython-wheels" -name '*.whl' -print -quit 2>/dev/null)
if [ -z "${built}" ]; then
    echo "::error title=Build failed::the installer built no wxPython wheel for ${os_tag}"
    exit 1
fi

# Unlike the installer, which only warns, a release wheel must have every module and the WebView for the Pavlovia login.
PSYCHOPY_DIR="${install_dir}/build" UV_INSTALL_DIR="${install_dir}/.uv"
if ! wxpython_loads; then
    echo "::error title=Build failed::the wheel for ${os_tag} was built but wxPython does not load"
    exit 1
fi
if ! "${PSYCHOPY_DIR}/.venv/bin/python" -c 'import wx.html2 as h; raise SystemExit(0 if h.WebView.IsBackendAvailable(h.WebViewBackendDefault) else 1)'; then
    echo "::error title=Build failed::the wheel for ${os_tag} has no WebView backend; WebKitGTK's development files were probably missing"
    exit 1
fi

# 'wheel tags' writes a copy with the build tag in both the file name and its WHEEL metadata.
if ! wheel=$("${UV_INSTALL_DIR}/uv" tool run --from wheel wheel tags --build "${build_tag}" "${built}"); then
    echo "::error title=Build failed::could not add the build tag ${build_tag} to $(basename "${built}")"
    exit 1
fi
if ! curl -sSf -o /dev/null -H "Authorization: token ${GITHUB_TOKEN}" -H "Content-Type: application/octet-stream" \
    --data-binary @"$(dirname "${built}")/${wheel}" \
    "https://uploads.github.com/repos/${GITHUB_REPOSITORY}/releases/$(jq -r .id <<<"${release}")/assets?name=${wheel}"; then
    echo "::error title=Upload failed::${wheel}"
    exit 1
fi

# A working wheel is uploaded even if a later step such as installing PsychoPy failed; the job still fails to show that.
if [ "${status}" -ne 0 ]; then
    echo "::error title=Installer failed::${wheel} was built and uploaded, but the installer exited with ${status}"
    exit "${status}"
fi
echo "::notice title=Built::${wheel}"
