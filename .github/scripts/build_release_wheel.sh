#!/bin/bash
# Puts the wxPython wheel the installer looks for on this system and Python version into the installer's GitHub release.
# The wheel is carried over from the latest release when that has it; otherwise the installer builds it with --build-wxpython,
# so release wheels are built exactly the way a user's own source build is, and must load in a full PsychoPy installation.
#
# Usage: build_release_wheel.sh PYTHON_VERSION [OS_TAG]
#   OS_TAG replaces the tag the installer derives from /etc/os-release; rolling distributions such as Arch use it.
# Run from the repository root with GITHUB_TOKEN and GITHUB_REPOSITORY set; needs curl and jq.

python_version="${1:?Usage: $0 PYTHON_VERSION [OS_TAG]}"
os_tag="${2:-}"

# Sourcing defines the installer's functions and settings without running it.
# shellcheck source=SCRIPTDIR/../../psychopy_linux_installer
source ./psychopy_linux_installer
LOG_FILE=/dev/null
detect_os_version
os_tag="${os_tag:-${OS_VERSION}}"
PYTHON_VERSION="${python_version}"
WXPYTHON_VERSION=$(default_wxpython_version "${python_version}")
wheel=$(release_wheel_name "${os_tag}")
release_tag="v${SCRIPT_VERSION}"
work_dir=$(mktemp -d)
install_dir="${work_dir}/install"

upload_wheel() {
    local release_id
    release_id=$(curl -sSf -H "Authorization: token ${GITHUB_TOKEN}" \
        "https://api.github.com/repos/${GITHUB_REPOSITORY}/releases/tags/${release_tag}" | jq -r .id) || return 1
    curl -sSf -o /dev/null -H "Authorization: token ${GITHUB_TOKEN}" -H "Content-Type: application/octet-stream" \
        --data-binary @"${work_dir}/${wheel}" \
        "https://uploads.github.com/repos/${GITHUB_REPOSITORY}/releases/${release_id}/assets?name=${wheel}"
}

echo "Wheel for ${os_tag}, Python ${python_version}, wxPython ${WXPYTHON_VERSION}: ${wheel}"

if curl -sfIL -o /dev/null "https://github.com/${GITHUB_REPOSITORY}/releases/download/${release_tag}/${wheel}"; then
    echo "::notice title=Skipped::${wheel} is already in ${release_tag}"
    exit 0
fi

# The new release is still a pre-release, so 'latest' is the previous full release.
if curl -sfL --retry 3 -o "${work_dir}/${wheel}" "https://github.com/${GITHUB_REPOSITORY}/releases/latest/download/${wheel}"; then
    upload_wheel || { echo "::error title=Upload failed::${wheel}"; exit 1; }
    echo "::notice title=Carried over::${wheel} from the latest release"
    exit 0
fi

# PsychoPy releases from 2025 on need Python 3.10 or newer; 2024.1.4 is the newest one the tests cover on 3.8 and 3.9.
psychopy_version="latest"
is_legacy_python "${python_version}" && psychopy_version="2024.1.4"

bash ./psychopy_linux_installer --non-interactive --force-overwrite --build-wxpython --log-level=debug \
    --python-version="${python_version}" --psychopy-version="${psychopy_version}" \
    --install-dir="${install_dir}" --venv-name=build --desktop-shortcuts=none --disable-path
status=$?

# build_wxpython keeps the wheel it built in the install directory's per-OS cache.
built=$(find "${install_dir}/.uv/wxpython-wheels" -name '*.whl' -print -quit 2>/dev/null)
if [ -z "${built}" ]; then
    echo "::error title=Build failed::${wheel}: the installer built no wxPython wheel"
    exit 1
fi
# The installer keeps the wheel before checking that it loads, so check again with its own test.
PSYCHOPY_DIR="${install_dir}/build" UV_INSTALL_DIR="${install_dir}/.uv"
if ! wxpython_loads; then
    echo "::error title=Build failed::${wheel} was built but wxPython does not load"
    exit 1
fi
cp "${built}" "${work_dir}/${wheel}"
upload_wheel || { echo "::error title=Upload failed::${wheel}"; exit 1; }

# A working wheel is uploaded even if a later installer step, such as installing PsychoPy, failed; the job still fails to show that.
if [ "${status}" -ne 0 ]; then
    echo "::error title=Installer failed::${wheel} was built and uploaded, but the installer exited with ${status}"
    exit "${status}"
fi
echo "::notice title=Built::${wheel}"
