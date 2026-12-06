#!/bin/bash
# Opens every window of the --gui binary on a virtual display and saves screenshots, on the distribution it runs on.
#
# Usage: gui_smoke.sh BINARY.gz SCREENSHOT_DIR
#   Installs only Xvfb and the X client libraries every desktop has; the binary itself must need nothing else.
set -euo pipefail
gz="$(realpath "${1:?gzipped GUI binary}")"
shots="$(realpath -m "${2:?screenshot directory}")"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mkdir -p "${shots}"

if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends xvfb libxcursor1 libxi6 libxkbcommon-x11-0 >/dev/null
elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q xorg-x11-server-Xvfb libXcursor libXi libXrandr libxkbcommon-x11 >/dev/null
elif command -v pacman >/dev/null 2>&1; then
    pacman -Sy --noconfirm --needed xorg-server-xvfb libxcursor libxi libxrandr libxkbcommon-x11 >/dev/null
elif command -v zypper >/dev/null 2>&1; then
    zypper --non-interactive install --no-recommends xorg-x11-server-Xvfb libXcursor1 libXi6 libXrandr2 libxkbcommon-x11-0 >/dev/null
fi

bin="$(mktemp -d)/psychopy_linux_installer_gui"
gzip -dc "${gz}" >"${bin}"
chmod 700 "${bin}"

# Without a display the GUI must say so with exit code 2, which the installer reports instead of hanging.
status=0
env -u DISPLAY -u WAYLAND_DISPLAY "${bin}" choose --text=x -- a 2>/dev/null || status=$?
[ "${status}" -eq 2 ] || { echo "ERROR: without a display the GUI exited with ${status}, not 2." >&2; exit 1; }

Xvfb :99 -screen 0 1280x2000x24 -nolisten tcp >/dev/null 2>&1 &
xvfb_pid=$!
trap 'kill "${xvfb_pid}" 2>/dev/null' EXIT
export DISPLAY=:99
unset WAYLAND_DISPLAY
for _ in $(seq 1 50); do
    [ -e /tmp/.X11-unix/X99 ] && break
    sleep 0.2
done

# The form gets the installer's real input, so the protocol is tested too.
form_input() {
    (
        # The installer isn't written for nounset or errexit.
        set +eu
        # shellcheck source=/dev/null
        source "${repo}/psychopy_linux_installer"
        gui_inputs
        printf '%s\0' "$@"
    )
}

form_input | "${bin}" form --smoke-test="${shots}/form.png"
form_input "preview=advanced,dark,tall" | "${bin}" form --smoke-test="${shots}/form-advanced-dark.png"
form_input "default.STUDIO=true" | "${bin}" form --smoke-test="${shots}/form-studio.png"
form_input "preview=progress" | "${bin}" form --smoke-test="${shots}/progress.png"
form_input "preview=success" | "${bin}" form --smoke-test="${shots}/success.png"
form_input "preview=progress,password,dark" | "${bin}" form --smoke-test="${shots}/password-dark.png"

# The installation window answers the installer over its socket until the screenshot ends it.
sock_dir="$(mktemp -d)"
form_input | "${bin}" session --socket="${sock_dir}/socket" --installer-pid=$$ --smoke-test="${shots}/session.png" &
session_pid=$!
for _ in $(seq 1 50); do
    [ -e "${sock_dir}/socket" ] && break
    sleep 0.1
done
send() { "${bin}" send --socket="${sock_dir}/socket" -- "$@"; }
send ping || { echo "ERROR: the installation window doesn't answer." >&2; exit 1; }
send steps "check=Check versions and options" "packages=Install system packages" "python=Set up Python"
send step packages
send "done" failed "Smoke test: the window reports a failed installation." ""
status=0
send unknown-request || status=$?
[ "${status}" -eq 2 ] || { echo "ERROR: an unknown request gave ${status}, not 2." >&2; exit 1; }
wait "${session_pid}"
status=0
send ping 2>/dev/null || status=$?
[ "${status}" -eq 2 ] || { echo "ERROR: with the window gone, send gave ${status}, not 2." >&2; exit 1; }
rm -rf "${sock_dir}"
"${bin}" choose --text='Directory /opt/psychopy/PsychoPy already exists.\n\nWhat would you like to do?' \
    --smoke-test="${shots}/choose.png" -- "Overwrite directory" "Cancel installation"
"${bin}" choose --text='Select the folder matching your Linux distribution.' --smoke-test="${shots}/choose-list.png" -- \
    debian-12 debian-13 fedora-41 fedora-42 ubuntu-22.04 ubuntu-24.04 "Build from source" "Cancel installation"
"${bin}" entry --title="Custom wxPython Wheel Index" --text='Enter the URL for a custom wxPython wheel index.' \
    --default="https://extras.wxpython.org/wxPython4/extras/linux/gtk3/ubuntu-24.04/" --smoke-test="${shots}/entry.png"

for shot in form form-advanced-dark form-studio progress success password-dark session choose choose-list entry; do
    [ -s "${shots}/${shot}.png" ] || { echo "ERROR: no screenshot of '${shot}'." >&2; exit 1; }
done
echo "All GUI windows opened; screenshots in ${shots}."
