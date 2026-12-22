#!/bin/bash
# Fast tests of the installer's logic; CI does the real installs.
# shellcheck disable=SC2030,SC2031,SC2034,SC2317,SC2329  # stubs and variables are used by the sourced installer

RED='\033[0;31m' GREEN='\033[0;32m' BLUE='\033[0;34m' BOLD='\033[1m' NC='\033[0m'
[[ -t 1 ]] || RED='' GREEN='' BLUE='' BOLD='' NC=''
INSTALLER="$(git rev-parse --show-toplevel)/psychopy_linux_installer"
ERRORS=0
CHECKS=0
# Every mktemp lands here, so a run leaves nothing behind.
TMPDIR="$(mktemp -d)"
export TMPDIR
trap 'rm -rf "${TMPDIR}"' EXIT

print_header() {
    echo -e "\n${BLUE}${BOLD}$1${NC}"
}

# Prints the path after -o in a stubbed curl or uv call.
output_path() {
    while [ $# -gt 1 ]; do
        [ "$1" = "-o" ] && echo "$2"
        shift
    done
}

# report STATUS DESCRIPTION DETAIL
report() {
    CHECKS=$((CHECKS + 1))
    if [ "$1" -eq 0 ]; then
        echo -e "${GREEN}PASS${NC}: $2"
    else
        echo -e "${RED}FAIL${NC}: $2 ($3)"
        ERRORS=$((ERRORS + 1))
    fi
}
assert_eq() { [ "$2" = "$3" ]; report $? "$1" "expected '$2', got '$3'"; }
assert_contains() { [[ "$2" == *"$3"* ]]; report $? "$1" "expected '$3' in '$2'"; }
assert_not_contains() { [[ "$2" != *"$3"* ]]; report $? "$1" "unexpected '$3' in '$2'"; }
# assert_true|assert_false DESCRIPTION -- COMMAND...
assert_true() {
    local description="$1"
    shift 2
    "$@"
    report $? "${description}" "expected success"
}
assert_false() {
    local description="$1"
    shift 2
    ! "$@"
    report $? "${description}" "expected failure"
}

# Sourcing skips main().
# shellcheck source=/dev/null
source "${INSTALLER}"

# Tests never use sudo, a package manager or the network.
sudo_wrapper() { "$@"; }
install_packages() { :; }
install_dependencies() { :; }
# Keeps the last message for tests; an ERROR exits like the real one.
log_message() {
    LAST_MESSAGE="$1"
    [[ "$1" == ERROR:* ]] && { echo "$1" >&2; exit 1; }
    return 0
}
# main's exit trap; also drops its /tmp log.
cleanup() { rm -rf "${WORK_DIR}" "${LOG_FILE}"; }
LOG_FILE="${TMPDIR}/test.log"

print_header "is_version_greater"

assert_true  "2.0.1 > 2.0.0" -- is_version_greater 2.0.1 2.0.0
assert_false "1.0 > 2.0 is false" -- is_version_greater 1.0 2.0
assert_false "equal versions are not greater" -- is_version_greater 1.0 1.0
assert_false "a non-numeric version is never greater" -- is_version_greater abc 1.0
assert_false "nothing is greater than a non-numeric version" -- is_version_greater 1.0 abc
assert_true  "a release candidate compares by its release number" -- is_version_greater 2026.2.0rc1 2026.1.99

print_header "suggested_wxpython_wheel_url"

# An ubuntu-24.04 wheel needs libtiff.so.6, which 22.04 lacks, so derivatives get their base's wheels.
wheel_url() { (OS_CODENAME="$1" UPSTREAM_STATUS="${2:-0}"; curl() { return "${UPSTREAM_STATUS}"; }; suggested_wxpython_wheel_url); }
assert_eq "jammy gets the ubuntu-22.04 wheels" "${WX_EXTRAS_URL}/ubuntu-22.04/" "$(wheel_url jammy)"
assert_eq "noble gets the ubuntu-24.04 wheels" "${WX_EXTRAS_URL}/ubuntu-24.04/" "$(wheel_url noble)"
assert_eq "resolute gets the ubuntu-26.04 wheels once upstream has them" "${WX_EXTRAS_URL}/ubuntu-26.04/" "$(wheel_url resolute)"
assert_eq "resolute falls back to ubuntu-24.04 until then" "${WX_EXTRAS_URL}/ubuntu-24.04/" "$(wheel_url resolute 22)"
assert_eq "an unknown codename gets the newest LTS wheels" "${WX_EXTRAS_URL}/ubuntu-24.04/" "$(wheel_url bookworm)"

print_header "suggest_wxpython_wheel_index"

suggestion() { (OS_ID="$1" OS_ID_LIKE="$2" OS_CODENAME=noble; suggest_wxpython_wheel_index; echo "${LAST_MESSAGE}"); }
assert_contains "an Ubuntu derivative is offered a wheel index" "$(suggestion pop "ubuntu debian")" "--wxpython-wheel-index=${WX_EXTRAS_URL}/ubuntu-24.04/"
assert_contains "so is Arch, which sets no ID_LIKE" "$(suggestion arch "")" "--wxpython-wheel-index=${WX_EXTRAS_URL}/ubuntu-24.04/"
assert_contains "other systems are told to browse the wheels" "$(suggestion fedora "")" "Browse available wheels"

print_header "check_build_space"

# build_space FREE_BYTES [ANSWER]: without ANSWER it runs non-interactively.
build_space() {
    (
        FREE="$1" ANSWER="$2" NON_INTERACTIVE=true LAST_MESSAGE=""
        [ -n "${ANSWER}" ] && NON_INTERACTIVE=false
        df() { printf 'Avail\n%s\n' "${FREE}"; }
        prompt_user() { echo "${ANSWER}"; }
        check_build_space /x && echo "go on: ${LAST_MESSAGE}"
    ) 2>&1
}
assert_eq "4 GB is enough" "go on: " "$(build_space 4000000000)"
assert_contains "less warns without asking" "$(build_space 3700000000)" "WARNING: Only 3.7 GB free in '/x'"
assert_contains "3.99 GB is not rounded up to enough" "$(build_space 3990000000)" "Only 3.9 GB free"
assert_eq "the user can build anyway" "go on: " "$(build_space 3700000000 "Build anyway")"
assert_contains "or cancel" "$(build_space 3700000000 "Cancel installation")" "Installation cancelled by user"

print_header "maybe_offer_studio"

prompt_user() { echo "${ANSWER}"; }
studio_release_exists() { [[ " 2026.1.3 2026.2.1 " == *" $1 "* ]]; }
# offer VERSION [ANSWER]: without ANSWER it runs non-interactively.
offer() {
    (
        STUDIO=false STUDIO_OFFER_DECIDED=false STUDIO_VERSION=latest LAST_MESSAGE=""
        PSYCHOPY_VERSION="$1" ANSWER="$2" NON_INTERACTIVE=true
        [ -n "${ANSWER}" ] && NON_INTERACTIVE=false
        maybe_offer_studio
        echo "studio=${STUDIO} version=${STUDIO_VERSION} message=${LAST_MESSAGE}"
    ) 2>&1
}
assert_eq "no offer before 2026.1" "studio=false version=latest message=" "$(offer 2025.1.0 "Install PsychoPy Studio instead")"
assert_eq "no offer when --studio is given" "" "$(STUDIO=true STUDIO_OFFER_DECIDED=false NON_INTERACTIVE=true PSYCHOPY_VERSION=2026.2.1 LAST_MESSAGE=""; maybe_offer_studio; echo "${LAST_MESSAGE}")"
assert_contains "non-interactive: the NOTE names --studio as the opt-in" "$(offer 2026.1.3)" "Pass --studio"
assert_eq "a second call, as in --gui mode, does not offer again" "" \
    "$(STUDIO=false STUDIO_OFFER_DECIDED=false NON_INTERACTIVE=true PSYCHOPY_VERSION=2026.2.1; maybe_offer_studio; LAST_MESSAGE=""; maybe_offer_studio; echo "${LAST_MESSAGE}")"
assert_eq "choosing classic keeps classic" "studio=false version=latest message=" "$(offer 2026.2.1 "Install classic PsychoPy App")"
assert_eq "choosing Studio installs the Studio release of the offered version" "studio=true version=2026.2.1 message=" "$(offer 2026.2.1 "Install PsychoPy Studio instead")"
assert_contains "without such a release, choosing Studio installs the latest Studio" "$(offer 2026.1.0 "Install PsychoPy Studio instead")" "studio=true version=latest message=NOTE: No PsychoPy Studio release"
assert_contains "switching to Studio warns about the classic-only options it ignores" \
    "$(CLASSIC_ONLY_ARGS=(--python-version --no-fonts); offer 2026.1.3 "Install PsychoPy Studio instead")" "--python-version --no-fonts"
assert_eq "cancelling stops the installer" "ERROR: Installation cancelled by user." "$(offer 2026.2.1 "Cancel installation")"
unset -f prompt_user studio_release_exists

print_header "parse_requirements_file"

req_dir="$(mktemp -d)"
mkdir "${req_dir}/wheels"
touch "${req_dir}/wheels/somepkg-1.0-py3-none-any.whl" "${req_dir}/wheels/some_plugin-2.0-py3-none-any.whl"
cat >"${req_dir}/requirements.txt" <<EOF
# a comment line, and a blank line follow

psychopy==2024.2.4
wxpython==4.2.3
numpy==1.26.4
pyglet==1.5.27
pywin32==306
comtypes==1.2.0 ; sys_platform == "win32"
pandas
requests[socks]==2.31.0
somepkg @ file://${req_dir}/wheels/somepkg-1.0-py3-none-any.whl
./wheels/some_plugin-2.0-py3-none-any.whl ; sys_platform == "linux"
./wheels/macpkg-1.0-py3-none-any.whl ; sys_platform == "darwin"
pyparallel==0.2.2 ; sys_platform == "linux" or sys_platform == "win32"
pexpect==4.9.0 ; sys_platform == "darwin" or sys_platform == "linux"
EOF
PYTHON_VERSION="" WXPYTHON_VERSION="" PSYCHOPY_VERSION=""
parse_requirements_file "${req_dir}/requirements.txt"
packages="${REQUIREMENTSFILE_PACKAGES}"

assert_eq "the psychopy pin sets the PsychoPy version" "2024.2.4" "${PSYCHOPY_VERSION}"
assert_eq "the wxpython pin sets the wxPython version" "4.2.3" "${WXPYTHON_VERSION}"
assert_not_contains "psychopy is installed separately" "${packages}" "psychopy=="
assert_not_contains "wxpython is installed separately" "${packages}" "wxpython=="
assert_contains "a pin is kept" "${packages}" "numpy==1.26.4"
assert_contains "a pyglet pin becomes a minimum" "${packages}" "pyglet>=1.5.27"
assert_contains "an unpinned package is installed too" ",${packages}," ",pandas,"
assert_contains "extras are kept" "${packages}" "requests[socks]==2.31.0"
assert_contains "a local wheel reference is kept" "${packages}" "somepkg @ file://"
assert_not_contains "Windows-only pywin32 is skipped" "${packages}" "pywin32"
assert_not_contains "a line marked for Windows is skipped" "${packages}" "comtypes"
assert_contains "a ./wheels path is kept" "${packages}" "some_plugin @ file://${req_dir}/wheels/some_plugin-2.0-py3-none-any.whl"
assert_not_contains "a wheel marked for macOS is skipped" "${packages}" "macpkg"
assert_contains "a line marked for Linux or Windows is kept" "${packages}" "pyparallel==0.2.2"
assert_contains "a line marked for macOS or Linux is kept" "${packages}" "pexpect==4.9.0"

print_header "install_pip_packages_with_fallback"

output=$(
    uv_pip_install() { [ "$*" = "good==1.0" ]; }
    log() { :; }
    log_message() { echo "$1"; }
    install_pip_packages_with_fallback "good==1.0,bad==1.0"
)
assert_contains "packages that could not be installed are named" "${output}" "could not be installed: bad==1.0"

print_header "process_arguments"

# Like main: no option is set beforehand.
parse_args() {
    local key
    for key in "${!DEFAULT_OPTS[@]}" REQUIREMENTS_FILE; do
        unset "${key}"
    done
    STUDIO=false
    process_arguments "$@"
}
accepted() { (parse_args "$@") >/dev/null 2>&1; }
# assert_rejected DESCRIPTION ARGS...
assert_rejected() {
    local description="$1" output rc
    shift
    output=$( (parse_args "$@") 2>&1 )
    rc=$?
    [ "${rc}" -eq 1 ] && [[ "${output}" == *ERROR* ]]
    report $? "${description}" "exit ${rc}"
}

assert_eq "options set their variables" "2024.2.4 /tmp/x true" \
    "$(parse_args --psychopy-version=2024.2.4 --install-dir=/tmp/x --no-fonts; echo "${PSYCHOPY_VERSION} ${INSTALL_DIR} ${NO_FONTS}")"
assert_eq "classic-only options are remembered for a later switch to Studio" "--python-version --no-fonts" \
    "$(parse_args --psychopy-version=2026.1.3 --python-version=3.10 --no-fonts; echo "${CLASSIC_ONLY_ARGS[*]}")"
assert_true "Studio options are accepted with --studio" -- accepted --studio --studio-version=2026.1.2 --remove-studio-settings
assert_rejected "an unknown option" --bogus
assert_rejected "an invalid --python-version" --python-version=notaversion
assert_rejected "an invalid --sudo-mode" --sudo-mode=bogus
assert_rejected "an invalid --log-level" --log-level=bogus
assert_rejected "--wxpython-wheel-index with --build-wxpython" --wxpython-wheel-index=https://example.com/ --build-wxpython
assert_rejected "a classic-only option with --studio" --studio --python-version=3.8
assert_rejected "a Studio-only option without --studio" --studio-version=2026.1.2
assert_eq "the window's uninstall options set their variables, one path per --uninstall" "/opt/p/A|/opt/p/B true" \
    "$(UNINSTALL_PATHS=() UNINSTALL_ALL=false; parse_args --uninstall=/opt/p/A --uninstall=/opt/p/B --uninstall-all; IFS='|'; echo "${UNINSTALL_PATHS[*]} ${UNINSTALL_ALL}")"
assert_rejected "--uninstall-all without --uninstall" --uninstall-all

print_header "create_rerun_command"

rerun_command() {
    (
        local key
        for key in "${!DEFAULT_OPTS[@]}"; do
            printf -v "${key}" '%s' "${DEFAULT_OPTS[${key}]}"
        done
        PSYCHOPY_VERSION=2024.2.4 BUILD_WXPYTHON=true INSTALL_DIR=/custom/dir ADDITIONAL_PACKAGES="numpy>=1.0"
        REQUIREMENTS_FILE=/some/requirements.txt STUDIO_VERSION=2026.1.2 STUDIO="$1"
        create_rerun_command
    )
}
rerun_cmd=$(rerun_command false)
assert_contains "a changed option is kept" "${rerun_cmd}" "--psychopy-version=2024.2.4"
assert_contains "a set flag is kept" "${rerun_cmd}" "--build-wxpython"
assert_contains "the requirements file is kept" "${rerun_cmd}" "--requirements-file=/some/requirements.txt"
assert_contains "values are shell-quoted" "${rerun_cmd}" "--additional-packages=numpy\\>=1.0"
assert_not_contains "options left at their default are omitted" "${rerun_cmd}" "--python-version="
assert_not_contains "classic omits Studio-only options" "${rerun_cmd}" "--studio"

# GUI mode resolves the PsychoPy version before Studio is picked.
rerun_cmd=$(rerun_command true)
assert_contains "Studio keeps --studio" "${rerun_cmd} " " --studio "
assert_contains "Studio keeps its version" "${rerun_cmd}" "--studio-version=2026.1.2"
assert_contains "Studio keeps shared options" "${rerun_cmd}" "--install-dir=/custom/dir"
for classic_flag in --psychopy-version --build-wxpython --requirements-file --additional-packages; do
    assert_not_contains "Studio omits ${classic_flag}" "${rerun_cmd}" "${classic_flag}"
done
read -r -a rerun_args <<<"${rerun_cmd#* }"
assert_true "the Studio rerun command is accepted" -- accepted "${rerun_args[@]}"
assert_eq "without an installer file, this release is downloaded again" \
    "bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/download/v${SCRIPT_VERSION}/psychopy_linux_installer) --studio" \
    "$(PSYCHOPY_INSTALLER_EMBEDDED=1; for key in "${!DEFAULT_OPTS[@]}"; do printf -v "${key}" '%s' "${DEFAULT_OPTS[${key}]}"; done; STUDIO=true REQUIREMENTS_FILE=""; create_rerun_command)"

print_header "uses_psychopy_app_module"

# A git-tag install never gets psychopy_app, so it keeps the venv's entry point.
app_module() { (PSYCHOPY_VERSION="$1" PSYCHOPY_GIT_TAG="$2"; uses_psychopy_app_module); }
assert_true  "2026.2.1 from PyPI uses psychopy_app" -- app_module 2026.2.1 false
assert_false "pre-split 2026.1.3 does not" -- app_module 2026.1.3 false
assert_false "a git-tag install of 2026.2.1 does not" -- app_module 2026.2.1 true
assert_false "'git' does not" -- app_module git false

print_header "check_pypi_python_compatibility"

# Feeds requires_python directly; a subshell because the ERROR stub exits.
compat_ok() {
    local spec="$1" pyver="$2"
    (
        curl() { :; }
        jq() { printf '%s\n' "${spec}"; }
        PYTHON_VERSION="${pyver}"
        check_pypi_python_compatibility "pkg" "1.0"
    ) >/dev/null 2>&1
}
assert_true  "exclusive upper bound allows the version below it (<3.13, py3.12)" -- compat_ok "<3.13,>=3.10" "3.12"
assert_false "exclusive upper bound rejects its own version (<3.13, py3.13)" -- compat_ok "<3.13,>=3.10" "3.13"
assert_true  "inclusive upper bound allows its own version (<=3.12, py3.12)" -- compat_ok ">=3.8,<=3.12" "3.12"
assert_false "inclusive upper bound rejects the version above it (<=3.12, py3.13)" -- compat_ok ">=3.8,<=3.12" "3.13"
assert_false "lower bound rejects older Python (>=3.10, py3.9)" -- compat_ok ">=3.10" "3.9"
assert_true  "lower bound accepts the exact minimum (>=3.10, py3.10)" -- compat_ok ">=3.10" "3.10"
assert_true  "patch-level Python satisfies a minor-version bound (>=3.9, py3.10.12)" -- compat_ok ">=3.9" "3.10.12"

print_header "check_psychopy_python_floor"

floor_ok() { (PSYCHOPY_VERSION="$1" PYTHON_VERSION="$2"; check_psychopy_python_floor) >/dev/null 2>&1; }
assert_false "psychopy 2025.1.0 + Python 3.8 is rejected" -- floor_ok 2025.1.0 3.8
assert_false "psychopy 2025.1.1 + Python 3.8.10 is rejected" -- floor_ok 2025.1.1 3.8.10
assert_true  "psychopy 2025.1.0 + Python 3.9 is allowed" -- floor_ok 2025.1.0 3.9
assert_true  "psychopy 2024.2.4 + Python 3.8 is allowed" -- floor_ok 2024.2.4 3.8
assert_true  "'git' is not blocked" -- floor_ok git 3.8

print_header "pick_legacy_wxpython_default"

legacy_wx() { (STUDIO=false PYTHON_VERSION="$1" WXPYTHON_VERSION="$2"; pick_legacy_wxpython_default; echo "${WXPYTHON_VERSION}"); }
assert_eq "Python 3.9 gets the legacy wxPython" "${WXPYTHON_LEGACY_VERSION}" "$(legacy_wx 3.9 "")"
assert_eq "an explicit wxPython version is kept" "4.2.2" "$(legacy_wx 3.8.10 4.2.2)"
assert_eq "Python 3.10 is left to the normal default" "" "$(legacy_wx 3.10 "")"

print_header "github_wheel_os_tags"

# os_tags VERSION ID ID_LIKE UBUNTU_BASE DEBIAN_BASE
os_tags() { (OS_VERSION="$1" OS_ID="$2" OS_ID_LIKE="$3" OS_UBUNTU_BASE="$4" OS_DEBIAN_BASE="$5"; github_wheel_os_tags | xargs); }
assert_eq "Mint 22 tries its own wheel, then the ubuntu-24 one" "linuxmint-22 ubuntu-24" "$(os_tags linuxmint-22 linuxmint "ubuntu debian" 24.04)"
assert_eq "Ubuntu itself has no fallback" "ubuntu-24" "$(os_tags ubuntu-24 ubuntu debian 24.04)"
assert_eq "Debian has no fallback" "debian-12" "$(os_tags debian-12 debian)"
assert_eq "LMDE falls back to the Debian wheel of its base" "linuxmint-7 debian-13" "$(os_tags linuxmint-7 linuxmint debian "" 13)"
assert_eq "an unknown OS has no tags" "" "$(os_tags unknown "")"
assert_eq "AlmaLinux falls back to the shared el wheel" "almalinux-9 el-9" "$(os_tags almalinux-9 almalinux "rhel centos fedora")"
assert_eq "RHEL uses the el wheel, not a Fedora one" "rhel-9 el-9" "$(os_tags rhel-9 rhel fedora)"
assert_eq "a Fedora-based distro falls back to the Fedora wheel" "nobara-44 fedora-44" "$(os_tags nobara-44 nobara fedora)"
assert_eq "Fedora itself is tried once" "fedora-45" "$(os_tags fedora-45 fedora)"
assert_eq "Arch falls back to the rolling arch wheel" "arch-20260927 arch" "$(os_tags arch-20260927 arch)"
assert_eq "Arch without lsb_release still gets the arch wheel" "arch" "$(os_tags unknown arch)"
assert_eq "an Arch-based distro gets the arch wheel" "manjarolinux-26 arch" "$(os_tags manjarolinux-26 manjaro arch)"

print_header "local wxPython wheel cache"

wheel_cache_tmp=$(mktemp -d)
# The network, uv and permission changes are stubbed; the source tarball, wheel copy and lookup are real.
run_wheel_cache() {
    (
        export TMPDIR="${wheel_cache_tmp}"
        WXPYTHON_WHEEL_CACHE_DIR="${wheel_cache_tmp}/wxpython-wheels" UV_INSTALL_DIR="/uv" PSYCHOPY_DIR="${wheel_cache_tmp}/venv" \
            OS_VERSION="${2}" PYTHON_VERSION="${3}" WXPYTHON_VERSION="4.3.1" BUILD_WXPYTHON=false NON_INTERACTIVE=true \
            WORK_DIR="${wheel_cache_tmp}/work"
        set_shared_permissions() { :; }
        # There is no real venv to import wx from.
        wxpython_loads() { :; }
        curl() {
            if [[ "$*" == *"pypi.org/pypi/wxpython/"* ]]; then
                echo '{"urls":[{"packagetype":"sdist","url":"https://files.example/wxpython-4.3.1.tar.gz"}]}'
                return
            fi
            local src
            src=$(mktemp -d)
            mkdir -p "${src}/wxpython-4.3.1" && touch "${src}/wxpython-4.3.1/pyproject.toml"
            tar -czf "$(output_path "$@")" -C "${src}" wxpython-4.3.1
        }
        log() {
            if [ "$1" = "uv" ]; then
                echo "UV: ${*:2}"
                [ "$2" = "build" ] && touch "$(output_path "$@")/wxpython-4.3.1-cp310-cp310-linux_x86_64.whl"
                return 0
            fi
            "$@"
        }
        if "${1}"; then echo "RC=0"; else echo "RC=1"; fi
    )
}

assert_eq "an empty cache skips the tier without calling uv" "RC=1" "$(run_wheel_cache install_wxpython_from_local_cache cachyos-rolling 3.10)"
output=$(run_wheel_cache build_wxpython cachyos-rolling 3.10)
assert_contains "the source build produces a wheel file instead of installing the source directory" "${output}" "UV: build "
assert_contains "the source build installs the built wheel" "${output}" "UV: pip install ${wheel_cache_tmp}/"
assert_true "the built wheel is kept in the per-OS cache" -- \
    test -f "${wheel_cache_tmp}/wxpython-wheels/cachyos-rolling/wxpython-4.3.1-cp310-cp310-linux_x86_64.whl"
assert_eq "the build folder in the installation is removed afterwards" "" "$(ls -A "${wheel_cache_tmp}/venv")"
output=$(run_wheel_cache install_wxpython_from_local_cache cachyos-rolling 3.10)
assert_contains "a reinstall finds the kept wheel" "${output}" "RC=0"
assert_contains "a reinstall installs from the per-OS cache" "${output}" "--find-links ${wheel_cache_tmp}/wxpython-wheels/cachyos-rolling"
assert_eq "a wheel for another Python is not used" "RC=1" "$(run_wheel_cache install_wxpython_from_local_cache cachyos-rolling 3.9)"
assert_eq "a wheel built on another OS release is not used" "RC=1" "$(run_wheel_cache install_wxpython_from_local_cache fedora-41 3.10)"

print_header "get_latest_studio_version"

latest_studio=$(
    curl() {
        cat <<'EOF'
[{"tag_name":"2026.3.0rc1","prerelease":true,"draft":false,"assets":[{"name":"PsychoPy_Studio_2026.3.0rc1.AppImage"}]},
 {"tag_name":"2026.2.5","prerelease":false,"draft":false,"assets":[{"name":"psychopy-2026.2.5.tar.gz"}]},
 {"tag_name":"2026.2.4","prerelease":false,"draft":false,"assets":[{"name":"notes.txt"},{"name":"PsychoPy_Studio_2026.2.4.AppImage"},{"name":"PsychoPy_Studio_2026.2.4.AppImage.zsync"}]}]
EOF
    }
    get_latest_studio_version result_version
    # shellcheck disable=SC2154  # assigned through the nameref
    echo "${result_version}"
)
assert_eq "latest Studio skips pre-releases and releases without an AppImage" "2026.2.4" "${latest_studio}"

print_header "write_desktop"

# StartupWMClass must match the app_id GTK derives from argv[0], or taskbars show a generic icon.
desktop_wm_class() {
    (
        resources_dir=$(mktemp -d)
        STUDIO="$1" PSYCHOPY_VERSION="$2" PSYCHOPY_GIT_TAG=false PSYCHOPY_DIR=/opt/psychopy/test
        write_desktop "${resources_dir}" "" "test" "psychopy.png"
        grep '^StartupWMClass=' "${resources_dir}/test.desktop"
    )
}
assert_eq "pre-2026.2 classic launches the psychopy script" "StartupWMClass=psychopy" "$(desktop_wm_class false 2024.1.4)"
assert_eq "2026.2+ classic launches -m psychopy_app.psychopyApp" "StartupWMClass=psychopyApp.py" "$(desktop_wm_class false 2026.2.4)"
assert_eq "Studio keeps its own class" "StartupWMClass=psychopy" "$(desktop_wm_class true 2026.2.4)"

print_header "installer GUI"

GUI_TEST_DIR="${TMPDIR}/gui-test"
mkdir -p "${GUI_TEST_DIR}"
# Fake GUI binary: records requests and replies as FAKE_* say.
FAKE_GUI="${GUI_TEST_DIR}/fake_gui"
cat >"${FAKE_GUI}" <<'FAKE'
#!/bin/bash
case "$1" in
--version) [ -z "${FAKE_BROKEN}" ]; exit ;;
session)
    # session --socket=PATH --installer-pid=PID: the socket appears once the window is up.
    cat >"${FAKE_INPUT:-/dev/null}"
    [ "${FAKE_SESSION_STATUS:-0}" = 0 ] && : >"${2#--socket=}"
    exit "${FAKE_SESSION_STATUS:-0}"
    ;;
send)
    # send --socket=PATH -- REQUEST ARG...
    shift 3
    request="$1"
    shift
    case "${request}" in
    ping) exit "${FAKE_PING:-0}" ;;
    form) printf '%s\0' ${FAKE_ARGS}; exit "${FAKE_STATUS:-0}" ;;
    choose | entry | password)
        printf '%s\n' "$@" >"${FAKE_INPUT:-/dev/null}"
        [ "${FAKE_STATUS:-0}" = 0 ] && printf '%s' "${FAKE_ANSWER}"
        exit "${FAKE_STATUS:-0}"
        ;;
    *) printf '%s|' "${request}" "$@" >>"${FAKE_SENT:-/dev/null}"; echo >>"${FAKE_SENT:-/dev/null}"; exit 0 ;;
    esac
    ;;
esac
exit 3
FAKE
chmod +x "${FAKE_GUI}"
export FAKE_INPUT="${GUI_TEST_DIR}/input" FAKE_SENT="${GUI_TEST_DIR}/sent"

# Runs the GUI form with the fake binary and prints the options it set, or how it ended.
rust_form_case() {
    (
        for key in "${!DEFAULT_OPTS[@]}"; do
            unset "${key}"
        done
        unset REQUIREMENTS_FILE
        LOG_FILE="${GUI_TEST_DIR}/log" GUI_SOCKET_DIR="${GUI_TEST_DIR}" GUI_SOCKET="${GUI_TEST_DIR}/socket" GUI_BIN="${FAKE_GUI}"
        STUDIO=false STUDIO_OFFER_DECIDED=false
        validate_user_list() { :; }
        # On fd 3, since show_gui's own output is discarded.
        exec 3>&1
        trap 'echo "EXIT $?" >&3' EXIT
        log_message() { case "$1" in ERROR:*) echo "ERROR" >&3; exit 1 ;; esac; }
        if show_gui >/dev/null 2>&1; then
            echo "python=${PYTHON_VERSION} fonts_off=${NO_FONTS} users=${TARGET_USERS[*]} offer_decided=${STUDIO_OFFER_DECIDED}"
        else
            echo "FAILED"
        fi
        trap - EXIT
    )
}
assert_eq "the form's answer becomes the options" "python=3.11 fonts_off=true users=alice bob offer_decided=true" \
    "$(FAKE_ARGS="--python-version=3.11 --no-fonts --target-users=alice,bob" FAKE_STATUS=0 rust_form_case)"
assert_eq "cancelling the form ends the installer without an error" "EXIT 0" "$(FAKE_STATUS=1 rust_form_case)"
assert_eq "a window that is gone is an error" $'ERROR\nEXIT 1' "$(FAKE_STATUS=2 rust_form_case)"

# start_gui_session: the window starts in the background with the installer's input, or says why not.
session_case() {
    (
        LOG_FILE="${GUI_TEST_DIR}/log" GUI_BIN="${FAKE_GUI}" GUI_SOCKET="" GUI_SOCKET_DIR="" GUI_PROBLEM=""
        if start_gui_session; then
            echo "socket=${GUI_SOCKET##*/}"
        else
            echo "failed: ${GUI_PROBLEM}"
        fi
        [ -n "${GUI_SOCKET_DIR}" ] && rm -rf "${GUI_SOCKET_DIR}"
    )
}
: >"${FAKE_SENT}"
assert_eq "the window starts and answers" "socket=socket" "$(FAKE_PING=0 session_case)"
assert_eq "it then follows the log" "log|${GUI_TEST_DIR}/log|" "$(cat "${FAKE_SENT}")"
gui_input="$(tr '\0' '\n' <"${FAKE_INPUT}")"
assert_contains "the window gets the installer version" "${gui_input}" "version=${SCRIPT_VERSION}"
assert_contains "the window gets the defaults" "${gui_input}" "default.INSTALL_DIR=${DEFAULT_OPTS[INSTALL_DIR]}"
assert_contains "the window gets the wheel pages" "${gui_input}" "wheel_page=${WHEEL_PAGES_URL}/"
assert_eq "a window that can't open says so" "failed: the installer window could not be opened (exit code 2)" \
    "$(FAKE_PING=2 FAKE_SESSION_STATUS=2 session_case)"

# run_gui (--gui): the window gives the options; without one it is an error.
run_gui_case() {
    (
        LOG_FILE="${GUI_TEST_DIR}/log" USE_GUI=unset
        setup_gui() { GUI_BIN="${BIN}" GUI_PROBLEM="no graphical display"; }
        start_gui_session() { [ "${WINDOW}" = yes ]; }
        check_script_update() { :; }
        show_gui() { echo "window"; }
        log_message() { case "$1" in ERROR:*) echo "${1}"; exit 1 ;; NOTE:*) echo "${1}" ;; esac; }
        run_gui
        echo "USE_GUI=${USE_GUI}"
    )
}
assert_eq "a window that opens takes the options" $'window\nUSE_GUI=true' "$(BIN=gui WINDOW=yes run_gui_case)"
assert_eq "--gui without a window is an error" "ERROR: GUI mode is not available: no graphical display. Run the installer without --gui instead (see --help for its options)." \
    "$(BIN="" run_gui_case)"
assert_eq "--gui with a window that fails to start is an error too" "ERROR: GUI mode is not available: no graphical display. Run the installer without --gui instead (see --help for its options)." \
    "$(BIN=gui WINDOW=no run_gui_case)"

# gui_finish: how the installation ended, as the window hears it.
finish_case() {
    (
        LOG_FILE="${GUI_TEST_DIR}/log" GUI_BIN="${FAKE_GUI}" GUI_SOCKET="${SOCKET-${GUI_TEST_DIR}/socket}"
        GUI_RESULT="${RESULT}" GUI_RESULT_MESSAGE="${RESULT:+Installed.}" GUI_START_COMMAND="${RESULT:+/opt/p/start_psychopy}"
        : >"${FAKE_SENT}"
        gui_finish "${1}"
        gui_finish "${1}"
        cat "${FAKE_SENT}"
    )
}
assert_eq "success says what to start, once" "done|success|Installed.|/opt/p/start_psychopy|" "$(RESULT=success finish_case 0)"
assert_eq "an error is a failure" "done|failed|||" "$(finish_case 1)"
assert_eq "ending without a result is a cancel" "done|cancelled|||" "$(finish_case 0)"
assert_eq "Ctrl-C or Stop is a cancel" "done|cancelled|||" "$(finish_case 130)"
assert_eq "without a window nothing is sent" "" "$(SOCKET="" finish_case 1)"

# prompt_user in GUI mode; reads the terminal answer from stdin when no window can ask.
prompt_case() {
    (
        # An earlier test removed prompt_user.
        # shellcheck source=/dev/null
        source "${INSTALLER}"
        USE_GUI=true GUI_BIN="${FAKE_GUI}" GUI_SOCKET="${GUI_TEST_DIR}/socket" LOG_FILE="${GUI_TEST_DIR}/log"
        log_message() { :; }
        answer=$(prompt_user "Directory exists.\\n\\nWhat now?" "Overwrite directory" "Cancel installation" 2>/dev/null <<<"2")
        echo "status=$? answer=${answer}"
    )
}
assert_eq "the window answers prompts" "status=0 answer=Overwrite directory" "$(FAKE_ANSWER="Overwrite directory" FAKE_STATUS=0 prompt_case)"
assert_eq "the message and options reach the window" $'Directory exists.\\n\\nWhat now?\nOverwrite directory\nCancel installation' "$(cat "${FAKE_INPUT}")"
assert_eq "cancelling a prompt gives no answer, which ends the installer" "status=0 answer=" "$(FAKE_STATUS=1 prompt_case)"
assert_eq "without the window the terminal asks" "status=0 answer=Cancel installation" "$(FAKE_STATUS=2 prompt_case)"

# gui_sudo_password: the window asks, 'sudo -S' checks; the stub accepts 'secret'.
password_case() {
    (
        GUI_BIN="${FAKE_GUI}" GUI_SOCKET="${SOCKET-${GUI_TEST_DIR}/socket}" LOG_FILE="${GUI_TEST_DIR}/log" CURRENT_USER=alice
        sudo() {
            local password
            [ "$1" = -S ] || return 1
            read -r password
            [ "${password}" = secret ] && return 0
            echo "Sorry, try again." >&2
            return 1
        }
        log_message() { case "$1" in ERROR:*) echo "${1}"; exit 1 ;; esac; }
        has_terminal() { [ -z "${NO_TTY}" ]; }
        if gui_sudo_password apt-get install -y x; then echo "ok${GUI_ASKPASS:+ ${GUI_ASKPASS} ${SUDO_ASKPASS##*/}}"; else echo "terminal"; fi
    )
}
assert_eq "the right password primes sudo" "ok" "$(FAKE_ANSWER=secret password_case)"
assert_eq "three wrong passwords end the installer" "ERROR: sudo did not accept the password three times." "$(FAKE_ANSWER=wrong password_case)"
assert_eq "no password ends the installer" "ERROR: Installation cancelled by user: no password was given for sudo." "$(FAKE_STATUS=1 password_case)"
assert_eq "without the window the terminal asks" "terminal" "$(SOCKET="" password_case)"
assert_eq "without a terminal later sudo calls ask the window's binary (askpass)" "ok -A fake_gui" "$(NO_TTY=1 FAKE_ANSWER=secret password_case)"

# setup_gui: which binary --gui uses, or why there is none.
setup_case() {
    (
        LOG_FILE="${GUI_TEST_DIR}/log" WORK_DIR="${GUI_TEST_DIR}" GUI_DIRS=()
        prepare_gui_binary() { GUI_PROBLEM="offline"; return 1; }
        log_message() { :; }
        log() { :; }
        setup_gui
        echo "${GUI_BIN:+${GUI_BIN##*/}}${GUI_PROBLEM}"
    )
}
# Through a file: all the functions together are longer than one argument may be.
{ declare -f; declare -p DEFAULT_OPTS; } >"${GUI_TEST_DIR}/functions.sh"
# shellcheck disable=SC2016  # $1 is the inner shell's
assert_eq "no display, no GUI" "no graphical display (neither DISPLAY nor WAYLAND_DISPLAY is set)" \
    "$(env -u DISPLAY -u WAYLAND_DISPLAY -u WAYLAND_SOCKET bash -c 'source "$1"; setup_case' _ "${GUI_TEST_DIR}/functions.sh")"
assert_eq "a local binary from PSYCHOPY_INSTALLER_GUI" "fake_gui" "$(DISPLAY=:9 PSYCHOPY_INSTALLER_GUI="${FAKE_GUI}" setup_case)"
assert_eq "a binary that doesn't run is not used" "'${FAKE_GUI}' (PSYCHOPY_INSTALLER_GUI) is not a working GUI binary" \
    "$(DISPLAY=:9 FAKE_BROKEN=1 PSYCHOPY_INSTALLER_GUI="${FAKE_GUI}" setup_case)"
assert_eq "without the release binary there is no GUI" "offline" "$(DISPLAY=:9 setup_case)"

# prepare_gui_binary with the "download" being a gzip of the fake binary.
gzip -c "${FAKE_GUI}" >"${GUI_TEST_DIR}/fake_gui.gz"
FAKE_GZ_SHA="$(sha256sum "${GUI_TEST_DIR}/fake_gui.gz" | cut -d' ' -f1)"
download_case() {
    (
        LOG_FILE="${GUI_TEST_DIR}/log" WORK_DIR="${GUI_TEST_DIR}" GUI_DIRS=() GUI_BIN="" GUI_PROBLEM=""
        XDG_RUNTIME_DIR="" HOME="${GUI_TEST_DIR}/home"
        gui_arch() { echo x86_64; }
        fetch_file() { [ "${DOWNLOAD}" = ok ] && cp "${GUI_TEST_DIR}/fake_gui.gz" "$2"; }
        gui_asset_sha256() { echo "${PUBLISHED_SHA}"; }
        log_message() { :; }
        log() { :; }
        if prepare_gui_binary; then
            echo "ok ${GUI_BIN#"${GUI_TEST_DIR}"/}" | sed 's/gui\.[A-Za-z0-9]*/gui.X/'
        else
            echo "failed: ${GUI_PROBLEM}"
        fi
    )
}
assert_eq "a verified download is unpacked and used" "ok gui.X/${GUI_ASSET}" "$(DOWNLOAD=ok PUBLISHED_SHA="${FAKE_GZ_SHA}" download_case)"
assert_eq "a wrong checksum is never run" "failed: checksum mismatch for '${GUI_ASSET}-x86_64.gz'" "$(DOWNLOAD=ok PUBLISHED_SHA="$(printf '0%.0s' {1..64})" download_case)"
assert_eq "no published checksum, no run" "failed: no published checksum for '${GUI_ASSET}-x86_64.gz', so it can't be verified" "$(DOWNLOAD=ok PUBLISHED_SHA="" download_case)"
assert_contains "a failed download is reported" "$(DOWNLOAD=no PUBLISHED_SHA="${FAKE_GZ_SHA}" download_case)" "failed: could not download"

print_header "main"

assert_eq "piped into bash, the installer runs main" "${SCRIPT_VERSION}" "$(bash -s -- --version <"${INSTALLER}")"

# Stops main at OS detection, the first step after the options are settled.
main_until_os() {
    (
        check_connection() { :; }
        detect_os_version() { echo "python=${PYTHON_VERSION} wx=${WXPYTHON_VERSION} studio=${STUDIO} dir=${INSTALL_DIR} existed=${INSTALL_DIR_EXISTED}"; exit 0; }
        main "$@" 2>&1
    )
}
assert_contains "exported option variables, as in python Docker images, are not taken as options" \
    "$(export PYTHON_VERSION=3.12.4 WXPYTHON_VERSION=4.2.0; main_until_os --studio --non-interactive)" \
    "python=${DEFAULT_OPTS[PYTHON_VERSION]} wx=${DEFAULT_OPTS[WXPYTHON_VERSION]} studio=true"
assert_contains "a Python version from the requirements file gets the legacy wxPython" \
    "$(parse_requirements_file() { PYTHON_VERSION=3.9; }; main_until_os --requirements-file=/x --non-interactive)" \
    "python=3.9 wx=${WXPYTHON_LEGACY_VERSION}"
# Installing git, curl or jq creates the install directory, which must still count as new.
assert_contains "the install directory is expanded and checked before anything is installed" \
    "$(main_until_os '--install-dir=~/no-such-psychopy-dir/' --non-interactive)" "dir=${HOME}/no-such-psychopy-dir existed=false"
for bad_name in ".." "." "a/b"; do
    assert_contains "--venv-name='${bad_name}' is rejected" "$(main_until_os --venv-name="${bad_name}" --non-interactive)" "must be a plain folder name"
done

output=$(
    check_connection() { echo "CHECKED_CONNECTION"; }
    mktemp() { echo "CREATED_TEMP_FILE"; return 1; }
    main --non-interactive --version 2>&1
)
assert_eq "--version answers before any network check or temp file" "${SCRIPT_VERSION}" "${output}"
output=$(
    check_connection() { echo "CHECKED_CONNECTION"; }
    mktemp() { echo "CREATED_TEMP_FILE"; return 1; }
    main --help 2>&1
)
assert_not_contains "--help needs no network check" "${output}" "CHECKED_CONNECTION"

# main_until_system_change ARGS...: main with OS detection stubbed and system changes reported.
main_until_system_change() {
    (
        check_connection() { :; }
        detect_os_version() { OS_VERSION_FULL="test"; }
        detect_package_manager() { PKG_MANAGER="apt-get"; }
        setup_psychopy_group_and_limits() { echo "CHANGED_SYSTEM"; }
        prepare_psychopy_directory() { echo "CHANGED_SYSTEM"; }
        main "$@" 2>&1
    )
}
output=$(curl() { return 22; }; main_until_system_change --psychopy-version=0.0.0 --non-interactive)
assert_contains "an unknown PsychoPy version is rejected" "${output}" "not found on PyPI"
assert_not_contains "an unknown PsychoPy version changes nothing on the system" "${output}" "CHANGED_SYSTEM"
existing_root="$(mktemp -d)"
mkdir "${existing_root}/existing"
output=$(
    check_pypi_for_version() { :; }
    check_pypi_python_compatibility() { :; }
    main_until_system_change --psychopy-version=2024.2.4 "--install-dir=${existing_root}" --venv-name=existing --non-interactive
)
assert_contains "an existing installation is not overwritten without --force-overwrite" "${output}" "already exists"
assert_not_contains "declining the overwrite changes nothing on the system" "${output}" "CHANGED_SYSTEM"

new_dir_root="$(mktemp -d)"
output=$(
    INSTALL_DIR="${new_dir_root}" PSYCHOPY_DIR="${new_dir_root}/p" INSTALL_DIR_EXISTED=false
    set_shared_permissions() { echo "SHARED $1 $2"; }
    prepare_psychopy_directory
)
assert_contains "an install directory created during this run is handed to the user as a whole" "${output}" "SHARED ${new_dir_root} recursive"

print_header "filter_installable_packages"

# picks INSTALLED ENTRY...: what is picked when INSTALLED is already on the system.
picks() {
    (
        PKG_MANAGER=pacman INSTALLED="$1"
        shift
        pacman() { printf '%s\n' gtk3 sdl2-compat pipewire-jack jack2; }
        is_package_installed() { [[ " ${INSTALLED} " == *" $1 "* ]]; }
        log() { :; }
        local -a selected
        filter_installable_packages selected "$@"
        echo "${selected[*]}"
    )
}
assert_eq "takes the first offered alternative and skips unknown names" "gtk3 sdl2-compat pipewire-jack" "$(picks "" gtk3 sdl2-compat/sdl2 pipewire-jack/jack2 not-in-repo)"
assert_eq "an installed alternative wins over an earlier offered one" "jack2" "$(picks jack2 pipewire-jack/jack2)"
assert_eq "an installed alternative counts even if no repository offers it" "sdl2" "$(picks sdl2 sdl2-compat/sdl2)"

print_header "install_packages"

# Only the two requested packages are recorded, not the systemd pulled in with them.
output=$(
    # shellcheck source=/dev/null  # the real install_packages, not the stub
    source "${INSTALLER}"
    LOG_FILE=/dev/null PKG_MANAGER=apt-get CLEANUP=false INSTALLED="base" PKG_MANAGER_UPDATED=true
    filter_installable_packages() { local -n requested=$1; shift; requested=("$@"); }
    is_package_installed() { [[ " ${INSTALLED} " == *" $1 "* ]]; }
    list_installed_packages() { tr ' ' '\n' <<<"${INSTALLED}" | sort; }
    sudo_wrapper() { INSTALLED="${INSTALLED} libfoo libbar systemd"; }
    save_installed_packages() { echo "SAVED $*"; }
    log_message() { :; }
    install_packages psychopy_deps libfoo libbar
    echo "MANIFEST ${PACKAGES_INSTALLED_BY_SCRIPT[*]}"
)
assert_contains "requested packages are recorded" "${output}" "SAVED libbar libfoo"
assert_not_contains "a dependency pulled in along the way is not" "${output}" "systemd"

# The package lists are refreshed only when something is missing, or when there are none.
refresh_case() {
    (
        # shellcheck source=/dev/null  # the real install_packages, not the stub
        source "${INSTALLER}"
        LOG_FILE=/dev/null PKG_MANAGER=apt-get CLEANUP=false PKG_MANAGER_UPDATED=false
        package_lists_present() { [ -z "${NO_LISTS}" ]; }
        filter_installable_packages() { local -n picked=$1; shift; picked=("$@"); }
        is_package_installed() { [[ " ${INSTALLED} " == *" $1 "* ]]; }
        list_installed_packages() { :; }
        sudo_wrapper() { if [ "$2" = update ]; then echo update; else echo "install ${*: -1}"; fi; }
        save_installed_packages() { :; }
        log_message() { :; }
        install_packages psychopy_deps libfoo libbar
        install_packages fonts libbaz
    ) | tr '\n' '|'
}
assert_eq "all installed: no refresh, nothing installed" "" "$(INSTALLED="libfoo libbar libbaz" refresh_case)"
assert_eq "something missing: one refresh, then the install" "update|install libbar|install libbaz|" "$(INSTALLED="libfoo" refresh_case)"
assert_eq "no lists at all: refresh first, even with nothing missing" "update|" "$(NO_LISTS=1 INSTALLED="libfoo libbar libbaz" refresh_case)"

print_header "pypi_json"

# CALLS counts requests; each URL is fetched once per run, and 'latest' also answers for its version.
pypi_case() {
    (
        WORK_DIR=$(mktemp -d) calls="${WORK_DIR}/calls"
        curl() {
            echo "${*: -1}" >>"${calls}"
            case "${*: -1}" in
            */missing/json) echo '{"message": "Not Found"}' ;;
            */psychopy/json | */psychopy/2026.2.5/json) echo '{"info": {"version": "2026.2.5", "requires_python": ">=3.9"}}' ;;
            esac
        }
        pypi_json psychopy | jq -r .info.version
        pypi_json psychopy | jq -r .info.version
        pypi_json psychopy/2026.2.5 | jq -r .info.requires_python
        pypi_json missing | jq -r '.info.version // "none"'
        pypi_json missing | jq -r '.info.version // "none"'
        echo "requests: $(sort "${calls}" | uniq -c | awk '{print $1}' | tr '\n' ' ')"
        rm -rf "${WORK_DIR}"
    ) | tr '\n' '|'
}
assert_eq "one request per package, 'latest' answers for its version, failures are asked again" "2026.2.5|2026.2.5|>=3.9|none|none|requests: 2 1 |" "$(pypi_case)"

print_header "uv_pip_install"

# log stands in for uv: it appends UV_OUTPUT to the log and fails UV_FAILURES times.
uv_retry_case() {
    (
        LOG_FILE="$(mktemp)" UV_INSTALL_DIR="/nonexistent" BUILD_DEPS_READY=false attempts=0
        log() {
            attempts=$((attempts + 1))
            [ "${attempts}" -gt "${UV_FAILURES}" ] && return 0
            echo "${UV_OUTPUT}" >>"${LOG_FILE}"
            return 1
        }
        ensure_build_deps() { BUILD_DEPS_READY=true; }
        uv_pip_install somepkg
        echo "rc=$? attempts=${attempts} build_deps=${BUILD_DEPS_READY}"
    )
}
assert_eq "wheels suffice: one attempt, no build tools" "rc=0 attempts=1 build_deps=false" "$(UV_FAILURES=0 uv_retry_case)"
assert_eq "no usable wheel: installs build tools and retries" "rc=0 attempts=2 build_deps=true" "$(UV_FAILURES=1 UV_OUTPUT='Because all versions of pocketsphinx have no usable wheels' uv_retry_case)"
# shellcheck disable=SC2016  # the backticks are uv's
assert_eq "failed build: installs build tools and retries" "rc=0 attempts=2 build_deps=true" "$(UV_FAILURES=1 UV_OUTPUT='error: Failed to build `dukpy==0.2.3`' uv_retry_case)"
assert_eq "unrelated failure: no build tools, no retry" "rc=1 attempts=1 build_deps=false" "$(UV_FAILURES=1 UV_OUTPUT='error: Request failed after 3 retries' uv_retry_case)"

print_header "set_shared_permissions"

perm_dir="$(mktemp -d)/install"
mkdir -p "${perm_dir}/bin"
echo "data" >"${perm_dir}/data.txt"
echo "#!/bin/sh" >"${perm_dir}/bin/tool"
chmod 777 "${perm_dir}" "${perm_dir}/bin/tool"
chmod 666 "${perm_dir}/data.txt"
set_shared_permissions "${perm_dir}" recursive
assert_eq "directories are writable only by the owner" "755" "$(stat -c %a "${perm_dir}")"
assert_eq "data files are writable only by the owner" "644" "$(stat -c %a "${perm_dir}/data.txt")"
assert_eq "executables stay executable for everyone" "755" "$(stat -c %a "${perm_dir}/bin/tool")"

print_header "verify_github_asset"

asset_file="$(mktemp)"
echo "payload" >"${asset_file}"
asset_sha="$(sha256sum "${asset_file}" | cut -d' ' -f1)"
verify_case() {
    (
        curl() { echo "${RELEASE_JSON}"; }
        log() { :; }
        verify_github_asset "${asset_file}" owner/repo v1 asset.whl
    )
}
RELEASE_JSON="{\"assets\":[{\"name\":\"asset.whl\",\"digest\":\"sha256:${asset_sha}\"}]}"
assert_true  "a matching published checksum passes" -- verify_case
RELEASE_JSON='{"assets":[{"name":"asset.whl","digest":"sha256:0000"}]}'
assert_false "a mismatching published checksum fails" -- verify_case
RELEASE_JSON='{"assets":[]}'
assert_true  "without a published checksum HTTPS alone is trusted" -- verify_case

print_header "removable_packages"

# Installed packages and what each depends on; 'other' was installed by the user and needs libB.
declare -A FAKE_DEPENDS=([other]="libB" [libA]="libC" [libB]="" [libC]="")
# Like 'pacman -Rp' and 'rpm -e --test': fails when a package that stays depends on one being removed.
fake_noncascading_remove() {
    local pkg dep
    for pkg in "${!FAKE_DEPENDS[@]}"; do
        [[ " $* " == *" ${pkg} "* ]] && continue
        for dep in ${FAKE_DEPENDS[${pkg}]}; do
            [[ " $* " == *" ${dep} "* ]] && return 1
        done
    done
    return 0
}
assert_eq "pacman: keeps what other software needs, removes the rest" "libA libC" "$(
    PKG_MANAGER=pacman
    pacman() { shift; fake_noncascading_remove "$@"; }
    removable_packages libA libB libC | sort | xargs
)"
assert_eq "rpm: everything goes when nothing outside depends on it" "libA libC" "$(
    PKG_MANAGER=dnf
    rpm() { shift 2; fake_noncascading_remove "$@"; }
    removable_packages libA libC | sort | xargs
)"
# apt cascades: removing libB would also remove 'other', which isn't ours.
assert_eq "apt: a removal that would cascade outside the set is skipped" "libA libC" "$(
    PKG_MANAGER=apt-get
    apt-get() {
        local pkg
        shift 2
        for pkg in "$@"; do
            echo "Remv ${pkg} [1.0]"
            [ "${pkg}" = libB ] && echo "Remv other:amd64 [1.0]"
        done
        return 0
    }
    removable_packages libA libB libC | sort | xargs
)"

print_header "needs_sudo"

assert_true  "permission denied asks for sudo" -- needs_sudo 1 "mkdir: cannot create directory '/opt/x': Permission denied"
assert_true  "an apt lock file asks for sudo" -- needs_sudo 100 "E: Could not open lock file /var/lib/dpkg/lock-frontend - open (13: Permission denied)"
assert_true  "pacman's root message asks for sudo" -- needs_sudo 1 "error: you cannot perform this operation unless you are root."
assert_false "a missing package is not a permission problem" -- needs_sudo 100 "E: Unable to locate package foo"
assert_false "success never asks for sudo" -- needs_sudo 0 ""

print_header "prompt_text_input"

assert_eq "only the answer reaches stdout, so callers can capture it" "https://x/" "$(USE_GUI=false; prompt_text_input "Pick an index" "https://x/" </dev/null 2>/dev/null)"

print_header "command_needs_root"

if [ "${EUID}" -ne 0 ]; then
    PKG_MANAGER=apt-get assert_true "the package manager needs root" -- command_needs_root apt-get install x
    assert_true  "a path under an unwritable directory needs root" -- command_needs_root mkdir -p /proc/psychopy/x
    assert_true  "writing into /etc from sh -c needs root" -- command_needs_root sh -c "printf x > /etc/x"
    assert_false "a path the user can write does not" -- command_needs_root mkdir -p "${TMPDIR}/new/dir"
else
    echo "Skipped: running as root."
fi

print_header "start_psychopy and its manifest"

# A fake installation like the installer makes, plus a foreign desktop entry and PATH link that must survive.
make_fake_install() {
    (
        INSTALL_DIR="$1" PSYCHOPY_DIR="$1/$2"
        PKG_MANAGER=none STUDIO=false PSYCHOPY_VERSION=2024.2.4 PSYCHOPY_GIT_TAG=false
        TARGET_USERS=("$(id -un)") PACKAGES_INSTALLED_BY_SCRIPT=()
        DESKTOP_FILES=("${INSTALL_DIR}/apps/$2.desktop" "${INSTALL_DIR}/apps/foreign.desktop")
        PSYCHOPY_LAUNCHER_LINK=("${INSTALL_DIR}/bin/$2" "${INSTALL_DIR}/bin/foreign")
        set_shared_permissions() { :; }
        mkdir -p "${PSYCHOPY_DIR}/.venv/bin" "${INSTALL_DIR}/.uv" "${INSTALL_DIR}/.python" "${INSTALL_DIR}/apps" "${INSTALL_DIR}/bin" "${INSTALL_DIR}/elsewhere"
        printf '#!/bin/bash\necho "FAKE_PSYCHOPY $*"\nenv | grep ^TMPDIR=\n' >"${PSYCHOPY_DIR}/.venv/bin/psychopy"
        chmod +x "${PSYCHOPY_DIR}/.venv/bin/psychopy"
        create_start_psychopy_wrapper
        resources_dir="${PSYCHOPY_DIR}/Resources"
        write_desktop "${INSTALL_DIR}/apps" "--no-splash" "$2" "psychopy.png"
        printf '[Desktop Entry]\nExec=%s/elsewhere/start_psychopy\nTryExec=%s/elsewhere/start_psychopy\n' "${INSTALL_DIR}" "${INSTALL_DIR}" >"${INSTALL_DIR}/apps/foreign.desktop"
        ln -sf "${PSYCHOPY_DIR}/start_psychopy" "${INSTALL_DIR}/bin/$2"
        ln -sf "${INSTALL_DIR}/elsewhere" "${INSTALL_DIR}/bin/foreign"
    )
}

# sudo always refuses and groupdel only reports, so uninstalling never touches the real group or /etc.
fake_bin="$(mktemp -d)"
printf '#!/bin/sh\nexit 1\n' >"${fake_bin}/sudo"
printf '#!/bin/sh\necho "GROUPDEL $*"\n' >"${fake_bin}/groupdel"
chmod +x "${fake_bin}/sudo" "${fake_bin}/groupdel"
uninstall() { PATH="${fake_bin}:${PATH}" "$@" 2>&1; }

# Quotes, a dollar sign and spaces in the path used to break the generated script or get expanded when it ran.
wrapper_root="$(mktemp -d)"
odd_dir="${wrapper_root}/lab \"A\" \$HOME dir"
make_fake_install "${odd_dir}" "PsychoPy-test"
odd_wrapper="${odd_dir}/PsychoPy-test/start_psychopy"

assert_true "start_psychopy is valid bash" -- bash -n "${odd_wrapper}"
if command -v shellcheck >/dev/null 2>&1; then
    assert_true "start_psychopy passes shellcheck" -- shellcheck "${odd_wrapper}"
fi
assert_eq "start_psychopy is identical for every installation" "" "$(grep -F "${odd_dir}" "${odd_wrapper}")"
assert_contains "the manifest records the launcher" "$(cat "${odd_dir}/PsychoPy-test/.install_manifest")" $'\nlauncher=psychopy\n'
assert_contains "start_psychopy launches PsychoPy from a path with quotes and \$" "$("${odd_wrapper}" -v 2>&1)" "FAKE_PSYCHOPY -v"
if command -v desktop-file-validate >/dev/null 2>&1; then
    assert_true "the desktop entry for a path with quotes and \$ is valid" -- desktop-file-validate "${odd_dir}/apps/PsychoPy-test.desktop"
fi

# A second installation in the same directory still needs the shared uv, Python, group and limits file.
make_fake_install "${odd_dir}" "PsychoPy-other"

temp_dir_of() { TMPDIR="${wrapper_root}/tmp" "$1" 2>&1 | sed -n 's/^TMPDIR=//p'; }
mkdir "${wrapper_root}/tmp"
own_temp_dir="$(temp_dir_of "${odd_wrapper}")"
assert_contains "an installation has its own temp directory" "${own_temp_dir}" "${wrapper_root}/tmp/psychopy-${UID}-"
assert_eq "it stays the same" "${own_temp_dir}" "$(temp_dir_of "${odd_wrapper}")"
assert_true "another installation has another one" -- test "${own_temp_dir}" != "$(temp_dir_of "${odd_dir}/PsychoPy-other/start_psychopy")"
rmdir "${own_temp_dir}" && ln -s /tmp "${own_temp_dir}"
assert_eq "a link is not used" "${wrapper_root}/tmp" "$(temp_dir_of "${odd_wrapper}")"

output=$(uninstall "${odd_wrapper}" --uninstall --non-interactive=y)
assert_contains "uninstall completes" "${output}" "Uninstallation complete."
assert_false "the installation directory is gone" -- test -e "${odd_dir}/PsychoPy-test"
assert_true "the other installation is untouched" -- test -x "${odd_dir}/PsychoPy-other/start_psychopy"
assert_true "uv stays while another installation uses it" -- test -d "${odd_dir}/.uv"
assert_not_contains "the psychopy group stays while another installation uses it" "${output}" "GROUPDEL"
assert_false "its desktop entry is removed" -- test -e "${odd_dir}/apps/PsychoPy-test.desktop"
assert_false "its PATH link is removed" -- test -L "${odd_dir}/bin/PsychoPy-test"
assert_true "an entry that starts something else stays" -- test -e "${odd_dir}/apps/foreign.desktop"
assert_true "a link that points elsewhere stays" -- test -L "${odd_dir}/bin/foreign"
assert_eq "the /tmp copy of the uninstaller is cleaned up" "" "$(find /tmp -maxdepth 1 -name 'psychopy_uninstaller.*' -newer "${odd_dir}/PsychoPy-other/start_psychopy" 2>/dev/null)"

# The last installation takes the shared files with it.
output=$(uninstall "${odd_dir}/PsychoPy-other/start_psychopy" --uninstall --non-interactive=y)
assert_false "uv goes with the last installation" -- test -e "${odd_dir}/.uv"
assert_contains "the psychopy group goes with the last installation" "${output}" "GROUPDEL psychopy"

# Mode 'n' is a reinstall: only this installation's own files go.
make_fake_install "${wrapper_root}/reinstall" "PsychoPy-test"
uninstall "${wrapper_root}/reinstall/PsychoPy-test/start_psychopy" --uninstall --non-interactive=n >/dev/null
assert_false "a reinstall removes the installation" -- test -e "${wrapper_root}/reinstall/PsychoPy-test"
assert_true "a reinstall keeps uv" -- test -d "${wrapper_root}/reinstall/.uv"

# The relocated uninstaller is told which directory to remove; it must refuse one that isn't an installation.
mkdir -p "${wrapper_root}/precious"
touch "${wrapper_root}/precious/start_psychopy"
make_fake_install "${wrapper_root}/guard" "PsychoPy-test"
output=$(_PSYCHOPY_UNINSTALL_DIR="${wrapper_root}/precious" uninstall "${wrapper_root}/guard/PsychoPy-test/start_psychopy" --uninstall --non-interactive=y)
assert_contains "a directory without a manifest is refused" "${output}" "not a PsychoPy installation"
assert_true "the refused directory is untouched" -- test -e "${wrapper_root}/precious/start_psychopy"

# In the terminal it asks before removing anything.
make_fake_install "${wrapper_root}/ask" "PsychoPy-test"
output=$(printf 'y\nn\n' | uninstall "${wrapper_root}/ask/PsychoPy-test/start_psychopy" --uninstall)
assert_contains "the terminal uninstall asks first" "${output}" "Aborting uninstallation."
assert_true "answering no keeps the installation" -- test -x "${wrapper_root}/ask/PsychoPy-test/start_psychopy"
output=$(printf 'y\ny\nn\nn\nn\nn\nn\n' | uninstall "${wrapper_root}/ask/PsychoPy-test/start_psychopy" --uninstall)
assert_false "answering yes removes it" -- test -e "${wrapper_root}/ask/PsychoPy-test"
assert_true "the shared files are asked about separately" -- test -d "${wrapper_root}/ask/.uv"

print_header "run_uninstall (the window's Uninstall view)"

# uninstall_case PATH...: ALL=true is --uninstall-all, ANSWER the confirmation.
uninstall_case() {
    (
        UNINSTALL_PATHS=("$@") UNINSTALL_ALL="${ALL:-false}" USE_GUI=false STEPS=() CURRENT_STEP=""
        prompt_user() { echo "$1" >"${GUI_TEST_DIR}/question"; echo "${ANSWER-Uninstall}"; }
        run_as_root() { echo "ROOT $*"; PATH="${fake_bin}:${PATH}" "$@" >>"${LOG_FILE}" 2>&1; }
        run_uninstall && echo "result=${GUI_RESULT}"
    ) 2>&1
}
make_fake_install "${wrapper_root}/window" "PsychoPy-test"
make_fake_install "${wrapper_root}/window" "PsychoPy-other"
(
    UNINSTALL_PATHS=("${wrapper_root}/window/PsychoPy-test") UNINSTALL_ALL=false USE_GUI=false STEPS=() CURRENT_STEP=""
    prompt_user() { echo Cancel; }
    # A file: the exit happens while stdout goes to /dev/null.
    trap 'echo "${GUI_RESULT_MESSAGE}" >"${GUI_TEST_DIR}/message"' EXIT
    run_uninstall >/dev/null
)
assert_eq "cancelling removes nothing, and says so" "Nothing was removed." "$(cat "${GUI_TEST_DIR}/message")"
assert_true "the installation is still there" -- test -x "${wrapper_root}/window/PsychoPy-test/start_psychopy"
assert_eq "only this installation runs as the user" "result=uninstalled" "$(uninstall_case "${wrapper_root}/window/PsychoPy-test")"
# Root only for what needs it: here a package it recorded; without one a user without sudo can remove it too.
printf 'package=jq\n' >>"${wrapper_root}/window/PsychoPy-other/.install_manifest"
assert_eq "everything with system-wide parts runs its uninstaller as root with =y" \
    "ROOT ${wrapper_root}/window/PsychoPy-other/start_psychopy --uninstall --non-interactive=y" \
    "$(getent() { return 2; }; LIMITS_FILE=/nonexistent ALL=true uninstall_case "${wrapper_root}/window/PsychoPy-other" | head -n1)"
mkdir -p "${wrapper_root}/plain/folder"
assert_contains "a folder without an uninstaller is refused" "$(uninstall_case "${wrapper_root}/plain/folder")" "has no uninstaller"
assert_contains "the root folder is refused" "$(uninstall_case /)" "is not an installation folder"

# Several at once: one question, every one removed, and the shared files go with the last.
make_fake_install "${wrapper_root}/several" "PsychoPy-a"
make_fake_install "${wrapper_root}/several" "PsychoPy-b"
make_fake_install "${wrapper_root}/several" "PsychoPy-c"
assert_contains "a folder without an uninstaller among them stops before anything goes" \
    "$(uninstall_case "${wrapper_root}/several/PsychoPy-a" "${wrapper_root}/plain/folder")" "has no uninstaller"
assert_true "so the first one is still there" -- test -x "${wrapper_root}/several/PsychoPy-a/start_psychopy"
assert_eq "two of three go in one run" "result=uninstalled" \
    "$(uninstall_case "${wrapper_root}/several/PsychoPy-a" "${wrapper_root}/several/PsychoPy-b")"
assert_contains "the question lists both" "$(cat "${GUI_TEST_DIR}/question")" "PsychoPy-a\\n${wrapper_root}/several/PsychoPy-b"
assert_true "the third stays" -- test -x "${wrapper_root}/several/PsychoPy-c/start_psychopy"
make_fake_install "${wrapper_root}/several" "PsychoPy-a"
ALL=true uninstall_case "${wrapper_root}/several/PsychoPy-a" "${wrapper_root}/several/PsychoPy-c" >/dev/null
assert_false "and uv goes with the last of them" -- test -e "${wrapper_root}/several/.uv"
make_fake_install "${wrapper_root}/own" "PsychoPy-test"
assert_eq "everything without system-wide parts runs as the user" "result=uninstalled" \
    "$(getent() { return 2; }; LIMITS_FILE=/nonexistent ALL=true uninstall_case "${wrapper_root}/own/PsychoPy-test")"
make_fake_install "${wrapper_root}/quiet" "PsychoPy-test"
assert_eq "--non-interactive removes without asking" "result=uninstalled" \
    "$(NON_INTERACTIVE=true ANSWER=Cancel uninstall_case "${wrapper_root}/quiet/PsychoPy-test")"
assert_eq "the steps name each installation" "check=Check the installations|remove0=Remove A|remove1=Remove B" \
    "$(UNINSTALL_PATHS=(/x/A /y/B) STUDIO=false; plan_steps; IFS='|'; echo "${STEPS[*]}")"
make_fake_install "${wrapper_root}/system" "PsychoPy-test"
chmod 555 "${wrapper_root}/system/apps"
assert_true "a menu entry in a folder the user can't write needs root" -- uninstall_needs_root "${wrapper_root}/system/PsychoPy-test"
chmod 755 "${wrapper_root}/system/apps"
assert_false "a user's own installation does not" -- uninstall_needs_root "${wrapper_root}/system/PsychoPy-test"

print_header "the window program's built-in installer"

assert_eq "the built-in copy names no installer file" "" "$(PSYCHOPY_INSTALLER_EMBEDDED=1 installer_file)"
# update_case ANSWER: a newer release exists; the window program's copy must never be rewritten.
update_case() {
    (
        PSYCHOPY_INSTALLER_EMBEDDED=1 SCRIPT_UPDATED=false USE_GUI=false
        curl() { echo "https://github.com/wieluk/psychopy_linux_installer/releases/tag/v99.0.0"; }
        prompt_user() { echo "${1%%$'\\n'*}" >&2; echo "$2|$3" >&2; echo "$1" | grep -q "99.0.0" && echo "${ANSWER}"; }
        xdg-open() { :; }
        trap 'echo "exit result=${GUI_RESULT}"' EXIT
        check_script_update
        trap - EXIT
        echo "continued"
    ) 2>&1
}
assert_contains "continuing keeps installing" "$(ANSWER="Continue with ${SCRIPT_VERSION}" update_case)" "continued"
assert_contains "opening the page ends with a note for the window" "$(ANSWER="Open the download page" update_case)" "exit result=newer"

# notify_case [TERMINAL]: an error in a run started without a terminal, with no window open.
fake_notify="$(mktemp -d)"
printf '#!/bin/sh\necho "NOTIFY $*"\n' >"${fake_notify}/notify-send"
chmod +x "${fake_notify}/notify-send"
notify_case() {
    (
        PATH="${fake_notify}:${PATH}" PSYCHOPY_INSTALLER_EMBEDDED="${EMBEDDED-1}" GUI_SOCKET="${SOCKET-}" LAST_ERROR="No internet connection."
        has_terminal() { [ -n "${TERMINAL}" ]; }
        notify_unseen_error
    )
}
assert_eq "an error nobody saw becomes a notification" "NOTIFY PsychoPy installer No internet connection. The log file '${LOG_FILE}' has the details." "$(notify_case)"
assert_eq "not with a terminal" "" "$(TERMINAL=1 notify_case)"
assert_eq "not when the window shows it" "" "$(SOCKET=/s notify_case)"
assert_eq "not when the installer runs as a script" "" "$(EMBEDDED="" notify_case)"

print_header "write_pip_constraints"

# constraints_case PSYCHOPY PYTHON [REQUIREMENTS_FILE_PACKAGES]
constraints_case() {
    (
        WORK_DIR="$(mktemp -d)" PSYCHOPY_VERSION="$1" PYTHON_VERSION="$2" REQUIREMENTSFILE_PACKAGES="${3:-}" UV_CONSTRAINT=""
        write_pip_constraints
        [ -z "${UV_CONSTRAINT}" ] || tr '\n' ' ' <"${UV_CONSTRAINT}"
    )
}
assert_eq "current PsychoPy only caps setuptools" "setuptools<82 " "$(constraints_case 2026.2.5 3.10)"
assert_eq "old PsychoPy on Python 3.8 pins numpy, pandas and ffpyplayer" "setuptools<82 numpy<2 pandas<2 ffpyplayer==4.5.2 psychopy-bids<2027 " "$(constraints_case 2022.2.5 3.8)"
assert_eq "Python 3.9 keeps numpy<2" "setuptools<82 numpy<2 psychopy-bids<2027 " "$(constraints_case 2024.2.4 3.9.13)"
assert_eq "an exact pin in the requirements file wins over a cap" "numpy<2 psychopy-bids<2027 " \
    "$(constraints_case 2024.2.4 3.9.13 "numpy-quaternion==1.0,setuptools==84.2.1,numpy>=1.0")"
for spec in "psychopy-bids==2027.1.0" "psychopy_bids @ file:///x/psychopy_bids-2027.1.0-py3-none-any.whl"; do
    assert_eq "'${spec}' wins over the cap" "setuptools<82 " "$(constraints_case 2025.1.1 3.10 "${spec}")"
done
assert_eq "with every cap pinned no constraints file is used" "" "$(constraints_case 2026.2.5 3.10 "setuptools==84.2.1")"

print_header "uv download"

assert_eq "x86_64 maps to uv's glibc build" "x86_64-unknown-linux-gnu" "$(uname() { echo x86_64; }; uv_target)"
assert_eq "unknown architectures are refused" "refused" "$(uname() { echo mips; }; uv_target || echo refused)"
output=$(
    WORK_DIR="$(mktemp -d)"
    UV_INSTALL_DIR="${WORK_DIR}/.uv"
    log() { "$@"; }
    curl() { echo "tampered" >"$(output_path "$@")"; }
    github_asset_sha256() { printf '%064d\n' 0; }
    install_uv 2>&1
)
assert_contains "a uv archive that doesn't match its checksum is refused" "${output}" "Checksum mismatch"

print_header "shared helpers"

assert_eq "python_abi of a minor version" "cp310" "$(python_abi 3.10)"
assert_eq "python_abi of a patch version" "cp39" "$(python_abi 3.9.13)"
assert_eq "Python 3.9 defaults to the legacy wxPython" "${WXPYTHON_LEGACY_VERSION}" "$(default_wxpython_version 3.9.13)"
assert_eq "Python 3.10 defaults to the current wxPython" "${DEFAULT_OPTS[WXPYTHON_VERSION]}" "$(default_wxpython_version 3.10)"
assert_false "Python 3.10 is not legacy (3.1 prefix must not match)" -- is_legacy_python 3.10
assert_eq "a system's wheel page drops dashes and dots" "opensuseleap16" "$(wheel_page_name opensuse-leap-16)"
assert_eq "the prebuilt step tries the page of this system, then of the one it is based on" \
    "${WHEEL_PAGES_URL}/linuxmint22/ ${WHEEL_PAGES_URL}/ubuntu24/" \
    "$(OS_VERSION=linuxmint-22 OS_ID=linuxmint OS_ID_LIKE="ubuntu debian" OS_UBUNTU_BASE=24.04 OS_DEBIAN_BASE=""
        install_wxpython_wheel() { printf '%s ' "$3"; return 1; }
        install_wxpython_from_github | xargs)"
assert_eq "package_command builds the apt-get install command" "apt-get install -y -qq --no-remove --no-install-recommends" \
    "$(cmd=(); PKG_MANAGER=apt-get; package_command cmd install; echo "${cmd[*]}")"
PKG_MANAGER=none assert_false "package_command refuses an unknown package manager" -- package_command cmd remove

print_header "install_wxpython wheel sources"

# Stubs everything install_wxpython does around trying the wheel sources.
stub_wxpython_checks() {
    UV_INSTALL_DIR="$(mktemp -d)"
    printf '#!/bin/sh\nexit 0\n' >"${UV_INSTALL_DIR}/uv" && chmod +x "${UV_INSTALL_DIR}/uv"
    WXPYTHON_VERSION=4.3.2 PSYCHOPY_DIR=/opt/psychopy/x OS_VERSION_LINK=ubuntu-24.04
    resolve_pypi_version() { :; }
    check_pypi_python_compatibility() { :; }
    wxpython_loads() { :; }
    check_wxpython_webview() { :; }
    suggest_wxpython_wheel_index() { :; }
}
# Records which sources are tried, in order; FIRST_WORKING names the first that succeeds.
wx_order_case() {
    (
        stub_wxpython_checks
        BUILD_WXPYTHON="${FORCE_BUILD:-false}" WXPYTHON_WHEEL_INDEX="${WHEEL_INDEX:-}" NON_INTERACTIVE=true tried=()
        try() { tried+=("$1"); [ "$1" = "${FIRST_WORKING}" ]; }
        install_wxpython_from_index() { try index; }
        install_wxpython_from_local_cache() { try cache; }
        install_wxpython_from_uv_cache() { try uvcache; }
        install_wxpython_wheel() { try pypi; }
        install_wxpython_from_extras() { try extras; }
        install_wxpython_from_github() { try github; }
        build_wxpython() { try build; }
        install_wxpython
        echo "${tried[*]}"
    )
}
assert_eq "no wheel anywhere: every source in order, then a source build" "cache uvcache pypi extras github build" "$(FIRST_WORKING=none wx_order_case)"
assert_eq "a given wheel index is tried first" "index cache uvcache pypi extras github build" "$(WHEEL_INDEX=https://x/ FIRST_WORKING=none wx_order_case)"
assert_eq "the first source that works ends the search" "cache uvcache pypi extras" "$(FIRST_WORKING=extras wx_order_case)"
assert_eq "a wheel in uv's cache ends the search before any server" "cache uvcache" "$(FIRST_WORKING=uvcache wx_order_case)"
assert_eq "--build-wxpython skips the wheels" "build" "$(FORCE_BUILD=true FIRST_WORKING=none wx_order_case)"

# wxPython from git: --build-wxpython bypasses uv's cache of an earlier build.
git_wx_case() {
    (
        stub_wxpython_checks
        WXPYTHON_VERSION=git BUILD_WXPYTHON="${FORCE_BUILD:-false}"
        install_wxpython_build_deps() { :; }
        log() { [ "$1" = uv ] && echo "$*"; }
        install_wxpython | grep "git+"
    )
}
assert_eq "git reuses uv's build of the same commit" "uv pip install git+https://github.com/wxWidgets/Phoenix" "$(git_wx_case)"
assert_eq "--build-wxpython builds git again" "uv pip install --no-cache git+https://github.com/wxWidgets/Phoenix" "$(FORCE_BUILD=true git_wx_case)"

# uv's cache is asked offline, with the extras page and every page of ours for this system.
uv_cache_case() {
    (
        OS_VERSION_LINK=ubuntu-26.04 OS_VERSION=ubuntu-26 OS_ID=ubuntu OS_ID_LIKE=debian OS_UBUNTU_BASE="" OS_DEBIAN_BASE="" WXPYTHON_VERSION=4.3.2
        uv() { echo "$*" >"${TMPDIR}/uv_args"; [ -n "${CACHED}" ]; }
        wxpython_loads() { :; }
        log_message() { echo "$*"; }
        install_wxpython_from_uv_cache && echo "INSTALLED"
        cat "${TMPDIR}/uv_args"
    )
}
out=$(CACHED=1 uv_cache_case)
assert_contains "a cached wheel is installed" "${out}" "INSTALLED"
assert_contains "without the network" "${out}" "pip install --offline"
assert_contains "the extras page is asked" "${out}" "--find-links ${WX_EXTRAS_URL}/ubuntu-26.04/"
assert_contains "so is ours" "${out}" "--find-links ${WHEEL_PAGES_URL}/ubuntu26/"
assert_not_contains "nothing cached: no install" "$(CACHED="" uv_cache_case)" "INSTALLED"

# uv tries extras.wxpython.org only when a quick look at the page finds a fitting wheel.
extras_case() {
    (
        OS_VERSION_LINK=ubuntu-26.04
        wxpython_index_wheels() { echo "curl ${*:2}" >&2; [ -n "${LISTED}" ] && echo "${1}${LISTED}"; }
        install_wxpython_wheel() { echo "uv $*"; }
        install_wxpython_from_extras 2>&1
    )
}
assert_eq "nothing listed: uv is not asked, the page only once and briefly" "curl ${CURL_QUICK_OPTS[*]}" "$(LISTED="" extras_case)"
assert_contains "a listed wheel is installed through the page" "$(LISTED=wxPython-4.3.2-cp310-cp310-linux_x86_64.whl extras_case)" "--find-links ${WX_EXTRAS_URL}/ubuntu-26.04/"

# A wheel from a wheel index the user named is kept where the next run's local cache looks.
kept_wheel_case() {
    (
        stub_wxpython_checks
        PYTHON_VERSION=3.10 OS_VERSION=testos-1 WORK_DIR=$(mktemp -d)
        index=$(mktemp -d)
        WXPYTHON_WHEEL_CACHE_DIR="${WORK_DIR}/cache"
        touch "${index}/wxPython-4.3.2-cp310-cp310-linux_$(uname -m).whl" "${index}/wxPython-4.3.2-cp311-cp311-linux_$(uname -m).whl"
        sudo_wrapper() { "$@"; }
        set_shared_permissions() { :; }
        install_wxpython_wheel() { [[ "$*" == *"$(wxpython_local_wheel_dir)"* ]] && echo "FROM CACHE"; [[ "$*" == *"${index}"* ]]; }
        install_wxpython_from_index "${index}/" >/dev/null
        ls "$(wxpython_local_wheel_dir)"
        install_wxpython_from_local_cache
        rm -rf "${WORK_DIR}" "${index}"
    ) 2>&1 | tr '\n' ' ' | xargs
}
assert_eq "a wheel from a named index is kept and found again" "wxPython-4.3.2-cp310-cp310-linux_$(uname -m).whl FROM CACHE" "$(kept_wheel_case)"

# No wheel anywhere: REPLIES answer the prompts ('|'-separated), CUSTOM is typed, WHEELS_AT has the wheel.
wx_prompt_case() {
    (
        stub_wxpython_checks
        BUILD_WXPYTHON=false NON_INTERACTIVE=false WXPYTHON_WHEEL_INDEX="" USE_GUI="${GUI:-false}" GUI_SOCKET="${GUI:+/x}"
        PYTHON_VERSION=3.10 OS_VERSION_FULL=testos-1
        answers_file=$(mktemp)
        tr '|' '\n' <<<"${REPLIES}" >"${answers_file}"
        install_wxpython_from_local_cache() { return 1; }
        install_wxpython_wheel() { return 1; }
        install_wxpython_from_uv_cache() { return 1; }
        install_wxpython_from_github() { return 1; }
        suggested_wxpython_wheel_url() { echo "${WX_EXTRAS_URL}/ubuntu-24.04/"; }
        curl() { printf '<a href="debian-12/">debian-12/</a>\n<a href="ubuntu-24.04/">ubuntu-24.04/</a>\n'; }
        # Takes the next answer.
        prompt_user() {
            head -n1 "${answers_file}"
            sed -i 1d "${answers_file}"
        }
        prompt_text_input() { echo "${CUSTOM}"; }
        wxpython_index_wheels() { [ "${1}" = "${WHEELS_AT}" ] && echo "${1}wxPython-4.3.2-cp310-cp310-linux_x86_64.whl"; }
        gui_send() { [ "$1" = wheel ] || return 2; printf '%s' "${GUI_ANSWER}"; return "${GUI_STATUS:-0}"; }
        install_wxpython_from_index() { echo "INDEX $1"; }
        build_wxpython() { echo "BUILD"; }
        log_message() { case "$1" in ERROR:*) echo "STOPPED"; exit 1 ;; esac; }
        install_wxpython
        rm -f "${answers_file}"
    ) 2>&1 | tr '\n' ' ' | xargs
}
extras="${WX_EXTRAS_URL}"
assert_eq "'Build from source' builds" "BUILD" "$(REPLIES="Build from source (30 minutes or more)" wx_prompt_case)"
assert_eq "'Cancel installation' stops without building" "STOPPED" "$(REPLIES="Cancel installation" wx_prompt_case)"
assert_eq "a picked folder with the wheel is installed" "INDEX ${extras}/ubuntu-24.04/" "$(REPLIES="ubuntu-24.04 (suggested)" WHEELS_AT="${extras}/ubuntu-24.04/" wx_prompt_case)"
assert_eq "a folder without the wheel is asked again" "INDEX ${extras}/ubuntu-24.04/" "$(REPLIES="debian-12|ubuntu-24.04 (suggested)" WHEELS_AT="${extras}/ubuntu-24.04/" wx_prompt_case)"
assert_eq "a typed wheel index is installed" "INDEX /wheels/" "$(REPLIES="Enter a wheel index URL or folder" CUSTOM=/wheels/ WHEELS_AT=/wheels/ wx_prompt_case)"
assert_eq "this system's folder is offered first" "OPTIONS ubuntu-24.04 (suggested) debian-12 Enter a wheel index URL or folder Build from source (30 minutes or more) Cancel installation" "$(
    (
        stub_wxpython_checks
        PYTHON_VERSION=3.10 OS_VERSION_FULL=testos-1 USE_GUI=false
        suggested_wxpython_wheel_url() { echo "${WX_EXTRAS_URL}/ubuntu-24.04/"; }
        curl() { printf '<a href="debian-12/">debian-12/</a>\n<a href="ubuntu-24.04/">ubuntu-24.04/</a>\n'; }
        prompt_user() { shift; echo "OPTIONS $*" >&2; echo "Cancel installation"; }
        select_wxpython_wheel_index
    ) 2>&1
)"
assert_eq "the window's wheel index is installed" "INDEX https://w/" "$(GUI=true GUI_ANSWER=https://w/ wx_prompt_case)"
assert_eq "the window's 'Build from source' builds" "BUILD" "$(GUI=true GUI_ANSWER="" wx_prompt_case)"
assert_eq "cancelling in the window stops without building" "STOPPED" "$(GUI=true GUI_STATUS=1 wx_prompt_case)"

echo -e "\n${BOLD}Summary:${NC}"
if [ "${ERRORS}" -ne 0 ]; then
    echo -e "${RED}${BOLD}${ERRORS} of ${CHECKS} checks failed.${NC}"
    exit 1
fi
echo -e "${GREEN}${BOLD}All ${CHECKS} checks passed.${NC}"
