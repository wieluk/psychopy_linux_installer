#!/bin/bash
# Steps of reusable_test.yaml. The installer runs as a non-root user with passwordless sudo, so its sudo handling is exercised
# even in containers, which run as root. Installs go to /tmp_dir/psychopy.
#
# Usage: ci_test.sh COMMAND [ARGS...]
#   setup                       create the test user and install Xvfb and a null ALSA device
#   pretend linuxmint-22        make the system report itself as that distribution
#   install INSTALLER_ARGS...   run the installer into /tmp_dir/psychopy
#   show-log                    print the newest installer log
#   verify KIND [VERSION]       classic or requirements: start_psychopy and PATH report the version and wx imports; studio: the AppImage is in place
#   compare-requirements FILE   report packages that differ from a requirements file
#   pytest                      run the PsychoPy tests under Xvfb
#   program                     compile the test experiment with Builder, run it under Xvfb and check its data
#   uninstall                   uninstall and check that nothing is left behind
#   cleanup                     remove /tmp_dir and the test user

set -e
TEST_USER=testpsychopyuser
INSTALL="/tmp_dir/psychopy"
SUDO=""
[ "$(id -u)" != "0" ] && SUDO="sudo"

# GitHub's Ubuntu images set XDG_CONFIG_HOME to the runner's folder in /etc/environment, which su's login applies too.
as_test_user() {
    ${SUDO} su - "${TEST_USER}" -c "unset XDG_CONFIG_HOME; $1"
}

package_manager() {
    local pm
    for pm in apt-get dnf yum pacman zypper; do
        command -v "${pm}" >/dev/null && { echo "${pm}"; return; }
    done
    echo "Unsupported package manager" >&2
    exit 1
}

# Starts Xvfb on :99 for the rest of this script; fails when the system has no Xvfb.
start_display() {
    if ! command -v Xvfb >/dev/null; then
        echo "::notice::No Xvfb on this system; skipping the steps that need a display."
        return 1
    fi
    Xvfb :99 -screen 0 1024x768x24 &
    # shellcheck disable=SC2064  # the PID is meant to be fixed now
    trap "kill $! 2>/dev/null || true" EXIT
    local i=0
    while [ ! -e /tmp/.X11-unix/X99 ] && [ "${i}" -lt 20 ]; do
        sleep 0.25
        i=$((i + 1))
    done
}

setup() {
    case "$(package_manager)" in
    apt-get) ${SUDO} apt-get update -qq && ${SUDO} apt-get install -y sudo passwd xvfb alsa-utils ;;
    dnf)
        # RHEL rebuilds as most lab machines run them: EPEL and CRB enabled (PortAudio, and from EL 10 on WebKitGTK, are only there).
        if grep -qE '^ID_LIKE=.*rhel' /etc/os-release; then
            ${SUDO} dnf install -y epel-release dnf-plugins-core && ${SUDO} crb enable
        fi
        ${SUDO} dnf install -y sudo shadow-utils alsa-utils
        # EL 10 has no Xvfb; the GUI steps are skipped there.
        ${SUDO} dnf install -y xorg-x11-server-Xvfb || echo "No Xvfb on this system"
        ;;
    yum) ${SUDO} yum install -y sudo passwd shadow-utils xorg-x11-server-Xvfb alsa-utils ;;
    pacman) ${SUDO} pacman -Syu --noconfirm sudo shadow xorg-server-xvfb alsa-utils ;;
    zypper) ${SUDO} zypper --non-interactive install sudo shadow xorg-x11-server-Xvfb alsa-utils ;;
    esac

    ${SUDO} useradd -m -s /bin/bash "${TEST_USER}"
    local rules="${TEST_USER} ALL=(ALL) NOPASSWD:ALL"
    # Some distros (openSUSE) make classic sudo require a tty even with NOPASSWD; sudo-rs (Ubuntu 26.04) doesn't know the setting.
    sudo --version 2>/dev/null | grep -q '^Sudo version' && rules+=$'\n'"Defaults:${TEST_USER} !requiretty"
    echo "${rules}" | ${SUDO} tee "/etc/sudoers.d/${TEST_USER}" >/dev/null
    ${SUDO} chmod 0440 "/etc/sudoers.d/${TEST_USER}"
    ${SUDO} mkdir -p "/home/${TEST_USER}/work"
    ${SUDO} cp -r "${GITHUB_WORKSPACE}"/. "/home/${TEST_USER}/work/"
    ${SUDO} chown -R "${TEST_USER}:${TEST_USER}" "/home/${TEST_USER}"
    ${SUDO} chmod +x "/home/${TEST_USER}/work/psychopy_linux_installer"

    # No /dev/snd in CI; a null-sink config lets PortAudio/ffpyplayer initialise without a real device.
    ${SUDO} tee /etc/asound.conf >/dev/null <<'EOF'
pcm.!default { type plug; slave.pcm "null"; }
ctl.!default { type hw; card 0; }
pcm.surround21 { type plug; slave.pcm "null"; }
pcm.surround40 { type plug; slave.pcm "null"; }
pcm.surround41 { type plug; slave.pcm "null"; }
pcm.surround50 { type plug; slave.pcm "null"; }
pcm.surround51 { type plug; slave.pcm "null"; }
pcm.surround71 { type plug; slave.pcm "null"; }
EOF
}

# Linux Mint has no container image; Ubuntu 24.04 that reports itself as Mint 22 tests the Ubuntu base wheel fallback.
pretend() {
    [ "$1" = "linuxmint-22" ] || { echo "Unknown distribution '$1'" >&2; exit 1; }
    ${SUDO} rm -f /etc/os-release
    ${SUDO} tee /etc/os-release <<'EOF'
NAME="Linux Mint"
VERSION="22.1 (Xia)"
ID=linuxmint
ID_LIKE="ubuntu debian"
PRETTY_NAME="Linux Mint 22.1"
VERSION_ID="22.1"
VERSION_CODENAME=xia
UBUNTU_CODENAME=noble
EOF
}

install() {
    ${SUDO} rm -rf /tmp_dir
    ${SUDO} mkdir /tmp_dir
    ${SUDO} chown "${TEST_USER}:${TEST_USER}" /tmp_dir
    as_test_user "cd ~/work && ./psychopy_linux_installer --install-dir=/tmp_dir --venv-name=psychopy -f --non-interactive $*"
}

show_log() {
    local log_file
    log_file=$(${SUDO} find /tmp /tmp_dir -name 'psychopy_linux_installer_*.log' -type f -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -n1 | cut -d' ' -f2-)
    if [ -z "${log_file}" ]; then
        echo "No installation logs found in either /tmp or /tmp_dir"
        return 0
    fi
    echo "=== Found installation log: ${log_file} ==="
    # The log is private to the test user.
    ${SUDO} cat "${log_file}"
    echo "==== End of log ===="
}

verify() {
    local kind="$1" version="${2:-}" pattern="PsychoPy3, version"
    if [ "${kind}" = "studio" ]; then
        # Studio is a GUI app; "-v" launches it instead of printing a version, so only check that the wrapper and AppImage are executable.
        as_test_user "[ -x ${INSTALL}/start_psychopy ] && find ${INSTALL} -maxdepth 1 -name 'PsychoPy_Studio_*.AppImage' -executable | grep -q ." ||
            { echo "PsychoPy Studio installation verification failed: wrapper or AppImage missing/not executable."; exit 1; }
    fi
    as_test_user "[ -e ~/Desktop/psychopy.desktop ]" || { echo "No Desktop shortcut at ~/Desktop/psychopy.desktop"; exit 1; }
    [ "${kind}" = "studio" ] && return 0
    [ "${version}" = "latest" ] && version=$(curl -s "https://pypi.org/pypi/psychopy/json" | jq -r .info.version)
    [ -n "${version}" ] && pattern+=" ${version}"
    as_test_user "${INSTALL}/start_psychopy -v" | grep -qE "${pattern}" ||
        { echo "start_psychopy -v doesn't report '${pattern}'"; exit 1; }
    as_test_user "psychopy -v" | grep -qE "${pattern}" ||
        { echo "psychopy not found in PATH or it doesn't report '${pattern}'"; exit 1; }
    # Neither -v nor pytest imports wx, so a missing runtime library would otherwise only break the GUI.
    as_test_user "${INSTALL}/.venv/bin/python -c 'import wx'" || { echo "wxPython cannot be imported"; exit 1; }
}

# Only reports: requirements the installer adjusts for Linux are expected to differ.
compare_requirements() {
    local line pkg want have differences=0
    local -A installed=()
    # Names compared the way pip normalizes them: PyYAML, pyyaml and py_yaml are one package.
    while IFS='=' read -r pkg _ have; do
        pkg="${pkg,,}"
        installed["${pkg//[_.]/-}"]="${have}"
    done < <("${INSTALL}/.venv/bin/python" -m pip list --format=freeze 2>/dev/null)

    while IFS= read -r line || [ -n "${line}" ]; do
        # Comments, blank lines and options such as --index-url don't name a package.
        [[ "${line%%#*}" =~ ^[[:space:]]*([A-Za-z0-9][A-Za-z0-9._-]*)[[:space:]]*(==[[:space:]]*([^[:space:];]+))? ]] || continue
        pkg="${BASH_REMATCH[1],,}"
        pkg="${pkg//[_.]/-}"
        want="${BASH_REMATCH[3]}"
        have="${installed[${pkg}]}"
        if [ -z "${have}" ]; then
            echo "Missing: ${pkg} (required ${want:-any version})"
            differences=1
        elif [ -n "${want}" ] && [ "${have}" != "${want}" ]; then
            echo "Version mismatch: ${pkg} (required ${want}, installed ${have})"
            differences=1
        fi
    done <"$1"
    [ "${differences}" -eq 0 ] && echo "All requirements match the installed environment."
    return 0
}

run_pytest() {
    start_display || return 0
    as_test_user "export DISPLAY=:99; cd ~/work && ${INSTALL}/.venv/bin/python -m pytest .github/psychopy_tests/pytest_installation.py -v --disable-warnings"
}

# Compiled by the installed PsychoPy's Builder, so it runs the code a user's experiment gets; then its 6 trials must be saved.
run_program() {
    local python="${INSTALL}/.venv/bin/python"
    start_display || return 0
    as_test_user "export DISPLAY=:99; cd ~/work/.github/psychopy_tests/test_program &&
        ${python} -m psychopy.scripts.psyexpCompile test_program.psyexp -o test_program.py &&
        ${python} test_program.py &&
        ${python} -c 'import glob; from psychopy.misc import fromFile; n = sum(r.get(\"congruent\") is not None for r in fromFile(glob.glob(\"data/*.psydat\")[0]).getAllEntries()); print(n, \"trials saved\"); raise SystemExit(n != 6)'"
}

uninstall() {
    local path fail=0
    # A failed install has already failed the job; there is nothing to uninstall then.
    if [ ! -e "${INSTALL}/start_psychopy" ]; then
        echo "Nothing to uninstall: ${INSTALL}/start_psychopy doesn't exist."
        return 0
    fi
    as_test_user "${INSTALL}/start_psychopy --uninstall --non-interactive=y"
    sleep 5
    for path in "/usr/local/bin/psychopy" "/home/${TEST_USER}/.local/bin/psychopy" \
        "/usr/share/applications/psychopy.desktop" "/home/${TEST_USER}/.local/share/applications/psychopy.desktop" \
        "/home/${TEST_USER}/Desktop/psychopy.desktop" "${INSTALL}"; do
        if [ -e "${path}" ]; then
            echo "FAIL: expected '${path}' to be removed by --uninstall, but it still exists"
            fail=1
        fi
    done
    [ "${fail}" -eq 0 ] || exit 1
    # The uninstaller removes system packages; sudo must still work afterwards.
    as_test_user "sudo -n true" || { echo "FAIL: sudo no longer works after uninstalling"; exit 1; }
    echo "Uninstall cleanup verified: venv, PATH symlink, and desktop shortcuts were all removed."
}

cleanup() {
    ${SUDO} rm -rf /tmp_dir
    ${SUDO} userdel -r "${TEST_USER}" 2>/dev/null || true
}

command="${1:?Usage: $0 COMMAND [ARGS...]}"
shift
case "${command}" in
setup) setup ;;
pretend) pretend "$@" ;;
install) install "$@" ;;
show-log) show_log ;;
verify) verify "$@" ;;
compare-requirements) compare_requirements "$@" ;;
pytest) run_pytest ;;
program) run_program ;;
uninstall) uninstall ;;
cleanup) cleanup ;;
*)
    echo "Unknown command '${command}'" >&2
    exit 1
    ;;
esac
