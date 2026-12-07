#!/bin/bash
# Opens every view of the --gui binary on a virtual display, on the distribution it runs on.
#
# Usage: gui_smoke.sh BINARY.gz
#   Installs only Xvfb and the X client libraries every desktop has; the binary itself must need nothing else.
set -euo pipefail
gz="$(realpath "${1:?gzipped GUI binary}")"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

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
env -u DISPLAY -u WAYLAND_DISPLAY "${bin}" session --smoke-test </dev/null 2>/dev/null || status=$?
[ "${status}" -eq 2 ] || { echo "ERROR: without a display the GUI exited with ${status}, not 2." >&2; exit 1; }

# It carries the installer of its commit, which it names in --version and starts when run without arguments.
version="$("${bin}" --version)"
[ "${version}" = "$("${repo}/psychopy_linux_installer" --version)" ] || { echo "ERROR: the GUI carries installer ${version}, not this one." >&2; exit 1; }
output="$(env -u DISPLAY -u WAYLAND_DISPLAY "${bin}" 2>&1)" && { echo "ERROR: the built-in installer succeeded without a display." >&2; exit 1; }
[[ "${output}" == *"GUI mode is not available"* ]] || { echo "ERROR: the built-in installer did not start: ${output}" >&2; exit 1; }

Xvfb :99 -screen 0 1280x2000x24 -nolisten tcp >/dev/null 2>&1 &
xvfb_pid=$!
trap 'kill "${xvfb_pid}" 2>/dev/null' EXIT
export DISPLAY=:99
unset WAYLAND_DISPLAY
for _ in $(seq 1 50); do
    [ -e /tmp/.X11-unix/X99 ] && break
    sleep 0.2
done

# The window gets the installer's real input, so the protocol is tested too; 'preview=' picks what it shows.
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

# A view that can't be drawn crashes the window.
view() {
    local name="${1}"
    shift
    form_input "$@" | "${bin}" session --smoke-test || { echo "ERROR: the window crashed showing '${name}'." >&2; exit 1; }
}
view form
view form-advanced-dark "preview=advanced,dark,tall"
view form-studio "default.STUDIO=true"
view progress "preview=progress"
view progress-output-dark "preview=progress,output,dark"
view success "preview=success"
view password-dark "preview=progress,password,dark"
view choose "preview=progress,choose"
view choose-tiles "preview=progress,tiles"
view choose-list "preview=progress,list"
view entry "preview=progress,entry"
view wheel "preview=progress,wheel"
view wheel-dark "preview=progress,wheel,dark"
# The Uninstall view lists what it finds: one installation it can remove, one it can't.
installs="$(mktemp -d)"
mkdir -p "${installs}/PsychoPy-2026.2.5-Python3.10" "${installs}/PsychoPy-old"
printf '#!/bin/bash\n# --uninstall --non-interactive\n' >"${installs}/PsychoPy-2026.2.5-Python3.10/start_psychopy"
printf 'installer_version=3.5.1\nlauncher=psychopy_app\n' >"${installs}/PsychoPy-2026.2.5-Python3.10/.install_manifest"
printf '#!/bin/bash\n' >"${installs}/PsychoPy-old/start_psychopy"
chmod +x "${installs}"/*/start_psychopy
view form-uninstall "preview=uninstall" "default.INSTALL_DIR=${installs}"
view form-uninstall-dark "preview=uninstall,dark" "default.INSTALL_DIR=${installs}"
view progress-uninstall "preview=uninstall,progress"
rm -rf "${installs}"

# The installation window answers the installer over its socket until the smoke test ends it.
sock_dir="$(mktemp -d)"
form_input | "${bin}" session --socket="${sock_dir}/socket" --installer-pid=$$ --smoke-test &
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
echo "All GUI views opened."
