#!/bin/bash
# Fast unit tests for pure installer logic; complements the Docker-based distro tests.

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'
PASS_SYMBOL="✓"
FAIL_SYMBOL="✗"

if [[ ! -t 1 ]]; then
    RED='' GREEN='' BLUE='' BOLD='' NC='' PASS_SYMBOL='' FAIL_SYMBOL=''
fi

PARENT_DIR=$(git rev-parse --show-toplevel)
INSTALLER="${PARENT_DIR}/psychopy_linux_installer"

ERRORS=0
CHECKS=0

print_header() {
    echo -e "\n${BLUE}${BOLD}$1${NC}"
    echo -e "${BLUE}$(printf '%.0s-' $(seq 1 ${#1}))${NC}\n"
}

# assert_eq DESCRIPTION EXPECTED ACTUAL
assert_eq() {
    local description="$1" expected="$2" actual="$3"
    ((CHECKS++))
    if [ "${expected}" = "${actual}" ]; then
        echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: ${description}"
    else
        echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: ${description} (expected '${expected}', got '${actual}')"
        ((ERRORS++))
    fi
}

# assert_true|assert_false DESCRIPTION -- COMMAND...
assert_true() {
    local description="$1"
    shift 2 # drop the literal '--'
    ((CHECKS++))
    if "$@"; then
        echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: ${description}"
    else
        echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: ${description} (expected success, got failure)"
        ((ERRORS++))
    fi
}

assert_false() {
    local description="$1"
    shift 2
    ((CHECKS++))
    if ! "$@"; then
        echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: ${description}"
    else
        echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: ${description} (expected failure, got success)"
        ((ERRORS++))
    fi
}

# assert_contains DESCRIPTION HAYSTACK NEEDLE
assert_contains() {
    local description="$1" haystack="$2" needle="$3"
    ((CHECKS++))
    if [[ "${haystack}" == *"${needle}"* ]]; then
        echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: ${description}"
    else
        echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: ${description} (expected to find '${needle}')"
        ((ERRORS++))
    fi
}

# ===============================================================================
# Load the installer's functions without running main() (guarded by the BASH_SOURCE-vs-0 check).
# ===============================================================================
# shellcheck source=/dev/null
source "${INSTALLER}"

# Make privileged/side-effecting helpers no-ops; unit tests never touch sudo, real package managers, or the network.
sudo_wrapper() { "$@"; }
install_packages() { :; }
install_dependencies() { :; }
log_message() {
    case "$1" in
    ERROR:*) echo "$1" >&2; exit 1 ;;
    esac
}
# shellcheck disable=SC2034  # read by functions sourced from the installer, not this file
LOG_FILE="$(mktemp)"
CURRENT_USER="$(id -un)"

# ===============================================================================
# is_version_greater
# ===============================================================================
print_header "is_version_greater"

assert_true  "2.0 > 1.0"            -- is_version_greater "2.0" "1.0"
assert_false "1.0 > 2.0 is false"   -- is_version_greater "1.0" "2.0"
assert_false "1.0 > 1.0 is false (equal)" -- is_version_greater "1.0" "1.0"
assert_true  "2.0.1 > 2.0.0"        -- is_version_greater "2.0.1" "2.0.0"
assert_false "non-numeric first arg is false" -- is_version_greater "abc" "1.0"
assert_false "non-numeric second arg is false" -- is_version_greater "1.0" "abc"

# ===============================================================================
# suggest_wxpython_wheel_index
# ===============================================================================
print_header "suggest_wxpython_wheel_index"

# Override the log_message stub locally to capture the message text for this section only.
captured_message=""
log_message() { captured_message="$1"; }

OS_ID_LIKE="ubuntu debian"
OS_VERSION_FULL="pop-22"
suggest_wxpython_wheel_index
assert_contains "ID_LIKE 'ubuntu debian' suggests the ubuntu-24.04 wheel index" "${captured_message}" "ubuntu-24.04"

OS_ID_LIKE="arch"
OS_VERSION_FULL="manjarolinux-25"
suggest_wxpython_wheel_index
assert_contains "ID_LIKE 'arch' also suggests the ubuntu-24.04 wheel index" "${captured_message}" "ubuntu-24.04"

OS_ID_LIKE="rhel fedora"
OS_VERSION_FULL="unknowndistro-1"
suggest_wxpython_wheel_index
assert_contains "unrecognized ID_LIKE falls back to the generic browse-manually message" "${captured_message}" "extras.wxpython.org"
((CHECKS++))
if [[ "${captured_message}" != *"ubuntu-24.04"* ]]; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: unrecognized ID_LIKE does not suggest a specific wheel index"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: unrecognized ID_LIKE does not suggest a specific wheel index"
    ((ERRORS++))
fi

# shellcheck disable=SC2034  # read by suggest_wxpython_wheel_index, sourced from the installer
OS_ID_LIKE=""
# shellcheck disable=SC2034
OS_VERSION_FULL="unknown"
suggest_wxpython_wheel_index
assert_contains "empty ID_LIKE falls back to the generic browse-manually message" "${captured_message}" "extras.wxpython.org"

# Ubuntu derivatives must get their base's index (UBUNTU_CODENAME): an ubuntu-24.04 wheel needs libtiff.so.6, which 22.04 lacks.
# shellcheck disable=SC2034  # read by suggest_wxpython_wheel_index, sourced from the installer
OS_ID_LIKE="ubuntu debian"
# shellcheck disable=SC2034
OS_VERSION_FULL="zorin-17"
OS_CODENAME="jammy"
suggest_wxpython_wheel_index
assert_contains "jammy-based derivative suggests the ubuntu-22.04 wheel index" "${captured_message}" "ubuntu-22.04"

OS_CODENAME="noble"
suggest_wxpython_wheel_index
assert_contains "noble-based derivative suggests the ubuntu-24.04 wheel index" "${captured_message}" "ubuntu-24.04"

OS_CODENAME="resolute"
curl() { return 22; }
suggest_wxpython_wheel_index
assert_contains "resolute-based derivative falls back to the ubuntu-24.04 index while upstream has no 26.04 folder" "${captured_message}" "ubuntu-24.04"
curl() { :; }
suggest_wxpython_wheel_index
assert_contains "resolute-based derivative suggests the ubuntu-26.04 index once upstream adds it" "${captured_message}" "ubuntu-26.04"
unset -f curl

OS_CODENAME="bookworm"
suggest_wxpython_wheel_index
assert_contains "unmapped codename falls back to the newest LTS wheel index" "${captured_message}" "ubuntu-24.04"
# shellcheck disable=SC2034  # reset so later sections see a clean codename
OS_CODENAME=""

log_message() {
    case "$1" in
    ERROR:*) echo "$1" >&2; exit 1 ;;
    esac
}

# ===============================================================================
# ubuntu_release_from_codename
# ===============================================================================
print_header "ubuntu_release_from_codename"

assert_eq "focal maps to 20.04" "20.04" "$(ubuntu_release_from_codename focal)"
assert_eq "jammy maps to 22.04" "22.04" "$(ubuntu_release_from_codename jammy)"
assert_eq "noble maps to 24.04" "24.04" "$(ubuntu_release_from_codename noble)"
assert_eq "unknown codename maps to nothing" "" "$(ubuntu_release_from_codename bookworm)"
assert_eq "empty codename maps to nothing" "" "$(ubuntu_release_from_codename "")"

# ===============================================================================
# maybe_offer_studio
# ===============================================================================
print_header "maybe_offer_studio"

captured_message=""
log_message() { captured_message="$1"; }

STUDIO=false NON_INTERACTIVE=true PSYCHOPY_VERSION="2025.1.0"
maybe_offer_studio
assert_eq "pre-Studio-availability version is a no-op in non-interactive mode" "false" "${STUDIO}"

STUDIO=false NON_INTERACTIVE=false PSYCHOPY_VERSION="2025.1.0"
maybe_offer_studio
assert_eq "pre-Studio-availability version is a no-op in interactive mode" "false" "${STUDIO}"

STUDIO=true NON_INTERACTIVE=true PSYCHOPY_VERSION="2023.1.0"
maybe_offer_studio
assert_eq "--studio already set short-circuits regardless of version" "true" "${STUDIO}"

STUDIO=false STUDIO_OFFER_DECIDED=false NON_INTERACTIVE=true PSYCHOPY_VERSION="2026.1.0"
captured_message=""
maybe_offer_studio
assert_eq "Studio-available-but-pre-split version offers Studio (STUDIO stays false, non-interactive)" "false" "${STUDIO}"
assert_contains "pre-split NOTE mentions --studio as the opt-in" "${captured_message}" "--studio"
((CHECKS++))
if [[ "${captured_message}" != *"psychopy_app"* ]]; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: pre-split NOTE does not mention psychopy_app"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: pre-split NOTE does not mention psychopy_app"
    ((ERRORS++))
fi

STUDIO=false STUDIO_OFFER_DECIDED=false NON_INTERACTIVE=true PSYCHOPY_VERSION="2026.2.1"
captured_message=""
maybe_offer_studio
assert_eq "non-interactive mode defaults to classic (STUDIO stays false)" "false" "${STUDIO}"
assert_contains "non-interactive NOTE mentions psychopy_app" "${captured_message}" "psychopy_app"
assert_contains "non-interactive NOTE mentions --studio as the opt-in" "${captured_message}" "--studio"

# A second call (as happens in --gui mode) must not re-prompt after a "classic" choice.
STUDIO=false STUDIO_OFFER_DECIDED=false NON_INTERACTIVE=true PSYCHOPY_VERSION="2026.2.1"
captured_message=""
maybe_offer_studio
captured_message=""
maybe_offer_studio
assert_eq "second call after a non-interactive 'classic' decision does not re-prompt" "" "${captured_message}"

prompt_user() { echo "${PROMPT_USER_RESPONSE}"; }
# Keeps the test offline.
studio_release_exists() { [[ " ${STUDIO_RELEASES} " == *" $1 "* ]]; }
STUDIO_RELEASES="2026.1.3 2026.2.1"

STUDIO=false STUDIO_OFFER_DECIDED=false NON_INTERACTIVE=false PSYCHOPY_VERSION="2026.2.1"
PROMPT_USER_RESPONSE="Install classic PsychoPy App"
maybe_offer_studio
assert_eq "interactive 'classic' choice leaves STUDIO false" "false" "${STUDIO}"

STUDIO=false STUDIO_OFFER_DECIDED=false NON_INTERACTIVE=false PSYCHOPY_VERSION="2026.2.1" STUDIO_VERSION="latest" CLASSIC_ONLY_ARGS=()
PROMPT_USER_RESPONSE="Install PsychoPy Studio instead"
maybe_offer_studio
assert_eq "interactive 'Studio' choice sets STUDIO true" "true" "${STUDIO}"
assert_eq "interactive 'Studio' choice installs the Studio release matching the offered version" "2026.2.1" "${STUDIO_VERSION}"

STUDIO=false STUDIO_OFFER_DECIDED=false NON_INTERACTIVE=false PSYCHOPY_VERSION="2026.1.0" STUDIO_VERSION="latest"
captured_message=""
maybe_offer_studio
assert_eq "'Studio' choice falls back to latest when that version has no Studio release" "latest" "${STUDIO_VERSION}"
assert_contains "falling back to latest Studio is announced" "${captured_message}" "latest PsychoPy Studio"

STUDIO=false STUDIO_OFFER_DECIDED=false NON_INTERACTIVE=false PSYCHOPY_VERSION="2026.1.3" STUDIO_VERSION="latest" CLASSIC_ONLY_ARGS=(--python-version --no-fonts)
captured_message=""
maybe_offer_studio
assert_contains "switching to Studio warns about the classic-only options that are now ignored" "${captured_message}" "--python-version --no-fonts"
# shellcheck disable=SC2034
CLASSIC_ONLY_ARGS=()
# Later process_arguments calls would reject a leftover Studio version.
STUDIO_VERSION=""
unset -f studio_release_exists

log_message() {
    case "$1" in
    ERROR:*) echo "$1" >&2; exit 1 ;;
    esac
}
# shellcheck disable=SC2034  # NON_INTERACTIVE read by maybe_offer_studio, sourced from the installer
output=$( (STUDIO=false; STUDIO_OFFER_DECIDED=false; NON_INTERACTIVE=false; PSYCHOPY_VERSION="2026.2.1"; PROMPT_USER_RESPONSE="Cancel installation"; maybe_offer_studio) 2>&1 )
rc=$?
assert_eq "interactive 'cancel' choice exits non-zero" "1" "${rc}"
assert_contains "interactive 'cancel' choice prints an ERROR" "${output}" "ERROR"

unset -f prompt_user

# ===============================================================================
# parse_requirements_file
# ===============================================================================
print_header "parse_requirements_file"

# Isolated fixture directory; rm -rf'd at the end of this section.
FIXTURE_DIR=$(mktemp -d)
REQ_FILE="${FIXTURE_DIR}/requirements.txt"
cat > "${REQ_FILE}" <<'EOF'
# a comment line, and a blank line follow

psychopy==2024.2.4
wxpython==4.2.3
numpy==1.26.4
pyglet==1.5.27
python-vlc==3.0.18
pywin32==306
somepkg @ file:///./wheels/somepkg-1.0-py3-none-any.whl
EOF
mkdir -p "${FIXTURE_DIR}/wheels"
touch "${FIXTURE_DIR}/wheels/somepkg-1.0-py3-none-any.whl"
# file:// wheel refs resolve relative to the requirements file's own directory; re-point the fixture there.
sed -i "s#file:///\./wheels/#file://${FIXTURE_DIR}/wheels/#" "${REQ_FILE}"

PYTHON_VERSION=""
WXPYTHON_VERSION=""
PSYCHOPY_VERSION=""
parse_requirements_file "${REQ_FILE}"

assert_eq "psychopy version extracted from requirements.txt" "2024.2.4" "${PSYCHOPY_VERSION}"
assert_eq "wxpython version extracted from requirements.txt" "4.2.3" "${WXPYTHON_VERSION}"
assert_contains "numpy pin passed through unchanged" "${REQUIREMENTSFILE_PACKAGES}" "numpy==1.26.4"
assert_contains "pyglet pin rewritten to >=" "${REQUIREMENTSFILE_PACKAGES}" "pyglet>=1.5.27"
assert_contains "python-vlc pin rewritten to >=" "${REQUIREMENTSFILE_PACKAGES}" "python-vlc>=3.0.18"
assert_contains "local wheel file:// reference passed through" "${REQUIREMENTSFILE_PACKAGES}" "somepkg @ file://"
((CHECKS++))
if [[ "${REQUIREMENTSFILE_PACKAGES}" != *"pywin32"* ]]; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: Windows-only pywin32 excluded from install list"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: Windows-only pywin32 excluded from install list"
    ((ERRORS++))
fi
((CHECKS++))
if [[ "${REQUIREMENTSFILE_PACKAGES}" != *"psychopy=="* && "${REQUIREMENTSFILE_PACKAGES}" != *"wxpython=="* ]]; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: psychopy/wxpython excluded from the extra-packages list (installed separately)"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: psychopy/wxpython excluded from the extra-packages list (installed separately)"
    ((ERRORS++))
fi
rm -rf "${FIXTURE_DIR}"

# ===============================================================================
# process_arguments
# ===============================================================================
print_header "process_arguments"

# Not run in a subshell: assert_* increments CHECKS/ERRORS in the caller's shell.
STUDIO=false PSYCHOPY_VERSION="" PYTHON_VERSION="" WXPYTHON_VERSION="" INSTALL_DIR=""
process_arguments --psychopy-version=2024.2.4 --python-version=3.10 --install-dir=/tmp/psychopy-test
assert_eq "process_arguments sets PSYCHOPY_VERSION" "2024.2.4" "${PSYCHOPY_VERSION}"
assert_eq "process_arguments sets PYTHON_VERSION" "3.10" "${PYTHON_VERSION}"
assert_eq "process_arguments sets INSTALL_DIR" "/tmp/psychopy-test" "${INSTALL_DIR}"

output=$( (process_arguments --python-version=notaversion) 2>&1 )
rc=$?
assert_eq "invalid --python-version exits non-zero" "1" "${rc}"
assert_contains "invalid --python-version prints an ERROR" "${output}" "ERROR"

output=$( (process_arguments --wxpython-wheel-index=https://example.com/ --build-wxpython) 2>&1 )
rc=$?
assert_eq "--wxpython-wheel-index + --build-wxpython conflict exits non-zero" "1" "${rc}"

output=$( (process_arguments --sudo-mode=bogus) 2>&1 )
rc=$?
assert_eq "invalid --sudo-mode exits non-zero" "1" "${rc}"

output=$( (process_arguments --log-level=bogus) 2>&1 )
rc=$?
assert_eq "invalid --log-level exits non-zero" "1" "${rc}"

STUDIO=false PSYCHOPY_VERSION="" PYTHON_VERSION=""
process_arguments --studio
assert_eq "process_arguments sets STUDIO" "true" "${STUDIO}"

STUDIO=false PSYCHOPY_VERSION="" PYTHON_VERSION=""
process_arguments --studio --studio-version=2026.1.2
assert_eq "process_arguments sets STUDIO_VERSION" "2026.1.2" "${STUDIO_VERSION}"

STUDIO=false STUDIO_VERSION="" PSYCHOPY_VERSION="" PYTHON_VERSION="" PSYCHOPY_APP_VERSION=""
process_arguments --psychopy-app-version=2026.2.0
assert_eq "process_arguments sets PSYCHOPY_APP_VERSION" "2026.2.0" "${PSYCHOPY_APP_VERSION}"

output=$( (STUDIO=false; process_arguments --studio --python-version=3.8) 2>&1 )
rc=$?
assert_eq "--studio + --python-version errors" "1" "${rc}"
assert_contains "--studio + --python-version prints an ERROR" "${output}" "ERROR"

output=$( (STUDIO=false; process_arguments --studio --additional-packages=foo) 2>&1 )
rc=$?
assert_eq "--studio + --additional-packages errors" "1" "${rc}"

output=$( (STUDIO=false; process_arguments --studio --psychopy-version=2026.2.1) 2>&1 )
rc=$?
assert_eq "--studio + --psychopy-version errors" "1" "${rc}"
assert_contains "--studio + --psychopy-version error mentions --studio-version" "${output}" "--studio-version"

output=$( (STUDIO=false; process_arguments --studio-version=2026.1.2) 2>&1 )
rc=$?
assert_eq "--studio-version without --studio errors" "1" "${rc}"

output=$( (STUDIO=false; process_arguments --remove-studio-settings) 2>&1 )
rc=$?
assert_eq "--remove-studio-settings without --studio errors" "1" "${rc}"

STUDIO=false PSYCHOPY_VERSION="" PYTHON_VERSION="" PSYCHOPY_APP_VERSION=""
process_arguments --studio --remove-studio-settings
assert_eq "process_arguments sets REMOVE_STUDIO_SETTINGS" "true" "${REMOVE_STUDIO_SETTINGS}"

output=$( (STUDIO=false; PSYCHOPY_APP_VERSION=""; process_arguments --studio --psychopy-app-version=2026.2.0) 2>&1 )
rc=$?
assert_eq "--studio + --psychopy-app-version errors" "1" "${rc}"

STUDIO=false STUDIO_VERSION="" REMOVE_STUDIO_SETTINGS=false PSYCHOPY_VERSION="" PSYCHOPY_APP_VERSION="" PYTHON_VERSION="" NO_FONTS=false
process_arguments --psychopy-version=2026.1.3 --python-version=3.10 --no-fonts
assert_eq "classic-only options given are remembered for a later switch to Studio" "--python-version --no-fonts" "${CLASSIC_ONLY_ARGS[*]}"
# shellcheck disable=SC2034
NO_FONTS=false

# ===============================================================================
# create_rerun_command
# ===============================================================================
print_header "create_rerun_command"

# Not run in a subshell: see the note above.
for key in "${!DEFAULT_OPTS[@]}"; do
    printf -v "${key}" '%s' "${DEFAULT_OPTS[${key}]}"
done
PSYCHOPY_VERSION="2024.2.4"
# shellcheck disable=SC2034  # read by create_rerun_command, sourced from the installer
BUILD_WXPYTHON=true
INSTALL_DIR="/custom/install/dir"
# shellcheck disable=SC2034
PSYCHOPY_APP_VERSION="2026.2.0"
# shellcheck disable=SC2034
REQUIREMENTS_FILE="/some/requirements.txt"
# shellcheck disable=SC2034
STUDIO_VERSION="2026.1.2"

# shellcheck disable=SC2034
STUDIO=false
rerun_cmd=$(create_rerun_command)
assert_contains "classic rerun command includes non-default psychopy-version" "${rerun_cmd}" "--psychopy-version=2024.2.4"
assert_contains "classic rerun command includes boolean flag for build-wxpython" "${rerun_cmd}" "--build-wxpython"
assert_contains "classic rerun command includes non-default install-dir" "${rerun_cmd}" "--install-dir=/custom/install/dir"
assert_contains "classic rerun command includes non-default psychopy-app-version" "${rerun_cmd}" "--psychopy-app-version=2026.2.0"
assert_contains "classic rerun command includes the requirements file" "${rerun_cmd}" "--requirements-file=/some/requirements.txt"
((CHECKS++))
if [[ "${rerun_cmd}" != *"--python-version="* ]]; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: rerun command omits options left at their default"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: rerun command omits options left at their default"
    ((ERRORS++))
fi
((CHECKS++))
if [[ "${rerun_cmd}" != *"--studio"* ]]; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: classic rerun command omits Studio-only options"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: classic rerun command omits Studio-only options (got '${rerun_cmd}')"
    ((ERRORS++))
fi

# GUI mode resolves the PsychoPy version before Studio is picked.
# shellcheck disable=SC2034
STUDIO=true
rerun_cmd=$(create_rerun_command)
assert_contains "Studio rerun command includes boolean flag for studio" "${rerun_cmd}" "--studio"
assert_contains "Studio rerun command includes non-default studio-version" "${rerun_cmd}" "--studio-version=2026.1.2"
assert_contains "Studio rerun command keeps shared options" "${rerun_cmd}" "--install-dir=/custom/install/dir"
for classic_flag in --psychopy-version --psychopy-app-version --build-wxpython --requirements-file; do
    ((CHECKS++))
    if [[ "${rerun_cmd}" != *"${classic_flag}"* ]]; then
        echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: Studio rerun command omits ${classic_flag}"
    else
        echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: Studio rerun command omits ${classic_flag} (got '${rerun_cmd}')"
        ((ERRORS++))
    fi
done
read -r -a rerun_args <<<"${rerun_cmd#* }"
# shellcheck disable=SC2034
output=$( (STUDIO=false; unset PSYCHOPY_VERSION PSYCHOPY_APP_VERSION PYTHON_VERSION WXPYTHON_VERSION WXPYTHON_WHEEL_INDEX ADDITIONAL_PACKAGES REQUIREMENTS_FILE STUDIO_VERSION; BUILD_WXPYTHON=false NO_FONTS=false REMOVE_PSYCHOPY_SETTINGS=false REMOVE_STUDIO_SETTINGS=false; process_arguments "${rerun_args[@]}") 2>&1 )
rc=$?
assert_eq "Studio rerun command is accepted by process_arguments" "0" "${rc}"
# shellcheck disable=SC2034
STUDIO=false
# shellcheck disable=SC2034
REQUIREMENTS_FILE=""

# ===============================================================================
# validate_user_list / get_real_users
# ===============================================================================
print_header "validate_user_list"

assert_true  "current user is a valid user" -- validate_user_list "${CURRENT_USER}"
assert_false "a made-up user is not valid" -- validate_user_list "definitely-not-a-real-user-xyz"

# ===============================================================================
# uses_psychopy_app_module
# ===============================================================================
print_header "uses_psychopy_app_module"

# The launcher, install step and final verification all gate on this predicate; a git-tag install never gets psychopy_app, so it must keep using the venv's entry point.
PSYCHOPY_GIT_TAG=false PSYCHOPY_VERSION="2026.2.1"
assert_true  "2026.2.1 from PyPI uses the psychopy_app module" -- uses_psychopy_app_module
PSYCHOPY_GIT_TAG=false PSYCHOPY_VERSION="2026.1.3"
assert_false "pre-split 2026.1.3 does not" -- uses_psychopy_app_module
PSYCHOPY_GIT_TAG=true PSYCHOPY_VERSION="2026.2.1"
assert_false "git-tag install of 2026.2.1 does not (psychopy_app is never installed for it)" -- uses_psychopy_app_module
PSYCHOPY_GIT_TAG=false PSYCHOPY_VERSION="git"
assert_false "'git' version does not" -- uses_psychopy_app_module
# shellcheck disable=SC2034  # read by uses_psychopy_app_module, sourced from the installer
PSYCHOPY_GIT_TAG=false

# ===============================================================================
# check_pypi_python_compatibility
# ===============================================================================
print_header "check_pypi_python_compatibility"

# Feeds requires_python directly to test the bound parsing, in a subshell because the ERROR stub exits.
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

# ===============================================================================
# check_psychopy_python_floor
# ===============================================================================
print_header "check_psychopy_python_floor"

floor_ok() {
    (
        PSYCHOPY_VERSION="$1" PYTHON_VERSION="$2"
        check_psychopy_python_floor
    ) >/dev/null 2>&1
}
assert_false "psychopy 2025.1.0 + Python 3.8 is rejected" -- floor_ok "2025.1.0" "3.8"
assert_false "psychopy 2025.1.1 + Python 3.8.10 is rejected" -- floor_ok "2025.1.1" "3.8.10"
assert_true  "psychopy 2025.1.0 + Python 3.9 is allowed" -- floor_ok "2025.1.0" "3.9"
assert_true  "psychopy 2024.2.4 + Python 3.8 is allowed" -- floor_ok "2024.2.4" "3.8"
assert_true  "'git' version is not blocked" -- floor_ok "git" "3.8"

# ===============================================================================
# pick_legacy_wxpython_default
# ===============================================================================
print_header "pick_legacy_wxpython_default"

STUDIO=false PYTHON_VERSION="3.9" WXPYTHON_VERSION=""
pick_legacy_wxpython_default
assert_eq "Python 3.9 without a wxPython version gets the legacy default" "${WXPYTHON_LEGACY_VERSION}" "${WXPYTHON_VERSION}"
STUDIO=false PYTHON_VERSION="3.8.10" WXPYTHON_VERSION="4.2.2"
pick_legacy_wxpython_default
assert_eq "an explicit wxPython version is kept" "4.2.2" "${WXPYTHON_VERSION}"
STUDIO=false PYTHON_VERSION="3.10" WXPYTHON_VERSION=""
pick_legacy_wxpython_default
assert_eq "Python 3.10 is left to the normal default" "" "${WXPYTHON_VERSION}"

# The requirements file can set the Python version.
((CHECKS++))
parse_line=$(grep -n 'parse_requirements_file "${REQUIREMENTS_FILE}"' "${INSTALLER}" | tail -n1 | cut -d: -f1)
pick_line=$(grep -n '^\s*pick_legacy_wxpython_default$' "${INSTALLER}" | cut -d: -f1)
if [ -n "${parse_line}" ] && [ -n "${pick_line}" ] && [ "${pick_line}" -gt "${parse_line}" ]; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: main picks the legacy wxPython default after parsing the requirements file"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: main picks the legacy wxPython default after parsing the requirements file (parse: ${parse_line}, pick: ${pick_line})"
    ((ERRORS++))
fi

# ===============================================================================
# github_wheel_os_tags
# ===============================================================================
print_header "github_wheel_os_tags"

OS_VERSION="linuxmint-22" OS_ID="linuxmint" OS_UBUNTU_BASE="24.04"
assert_eq "Mint 22 tries its own wheel, then the ubuntu-24 wheel" "linuxmint-22 ubuntu-24" "$(github_wheel_os_tags | xargs)"
OS_VERSION="pop-22" OS_ID="pop" OS_UBUNTU_BASE="22.04"
assert_eq "Pop!_OS 22 falls back to the ubuntu-22 wheel" "pop-22 ubuntu-22" "$(github_wheel_os_tags | xargs)"
OS_VERSION="linuxmint-23" OS_ID="linuxmint" OS_UBUNTU_BASE="$(ubuntu_release_from_codename resolute)"
assert_eq "a resolute-based derivative falls back to the ubuntu-26 wheel" "linuxmint-23 ubuntu-26" "$(github_wheel_os_tags | xargs)"
OS_VERSION="ubuntu-24" OS_ID="ubuntu" OS_UBUNTU_BASE="24.04"
assert_eq "Ubuntu itself has no fallback" "ubuntu-24" "$(github_wheel_os_tags | xargs)"
OS_VERSION="debian-12" OS_ID="debian" OS_UBUNTU_BASE=""
assert_eq "non-Ubuntu distros have no fallback" "debian-12" "$(github_wheel_os_tags | xargs)"
# shellcheck disable=SC2034  # read by github_wheel_os_tags, sourced from the installer
OS_VERSION="unknown" OS_ID="" OS_UBUNTU_BASE=""
assert_eq "unknown OS yields no tags" "" "$(github_wheel_os_tags | xargs)"
# shellcheck disable=SC2034  # read by github_wheel_os_tags, sourced from the installer
OS_VERSION="almalinux-9" OS_ID="almalinux" OS_ID_LIKE="rhel centos fedora"
assert_eq "AlmaLinux 9 falls back to the shared el-9 wheel" "almalinux-9 el-9" "$(github_wheel_os_tags | xargs)"
OS_VERSION="rocky-10" OS_ID="rocky" OS_ID_LIKE="rhel centos fedora"
assert_eq "Rocky Linux 10 falls back to the shared el-10 wheel" "rocky-10 el-10" "$(github_wheel_os_tags | xargs)"
OS_VERSION="rhel-9" OS_ID="rhel" OS_ID_LIKE="fedora"
assert_eq "RHEL itself uses the el wheel, not a Fedora one" "rhel-9 el-9" "$(github_wheel_os_tags | xargs)"
OS_VERSION="centos-10" OS_ID="centos" OS_ID_LIKE="rhel fedora"
assert_eq "CentOS Stream 10 falls back to the el-10 wheel" "centos-10 el-10" "$(github_wheel_os_tags | xargs)"
OS_VERSION="nobara-44" OS_ID="nobara" OS_ID_LIKE="fedora"
assert_eq "a Fedora-based distro falls back to the Fedora wheel of its version" "nobara-44 fedora-44" "$(github_wheel_os_tags | xargs)"
OS_VERSION="fedora-45" OS_ID="fedora" OS_ID_LIKE=""
assert_eq "Fedora itself is tried once" "fedora-45" "$(github_wheel_os_tags | xargs)"
OS_VERSION="linuxmint-7" OS_ID="linuxmint" OS_ID_LIKE="debian" OS_DEBIAN_BASE="$(debian_release_from_codename trixie)"
assert_eq "LMDE falls back to the Debian wheel of its base" "linuxmint-7 debian-13" "$(github_wheel_os_tags | xargs)"
# shellcheck disable=SC2034  # reset so later sections see no Debian base
OS_DEBIAN_BASE=""
OS_ID_LIKE=""
OS_VERSION="arch-20260927" OS_ID="arch" OS_UBUNTU_BASE=""
assert_eq "Arch docker image falls back to the rolling arch wheel" "arch-20260927 arch" "$(github_wheel_os_tags | xargs)"
OS_VERSION="unknown" OS_ID="arch" OS_UBUNTU_BASE=""
assert_eq "Arch without lsb_release still tries the arch wheel" "arch" "$(github_wheel_os_tags | xargs)"
OS_ID_LIKE="arch"
OS_VERSION="manjarolinux-26" OS_ID="manjaro" OS_UBUNTU_BASE=""
assert_eq "Manjaro falls back to the arch wheel" "manjarolinux-26 arch" "$(github_wheel_os_tags | xargs)"
# shellcheck disable=SC2034  # read by github_wheel_os_tags, sourced from the installer
OS_VERSION="cachyos-rolling" OS_ID="cachyos" OS_UBUNTU_BASE=""
assert_eq "CachyOS falls back to the arch wheel" "cachyos-rolling arch" "$(github_wheel_os_tags | xargs)"
# shellcheck disable=SC2034  # reset so later sections see no ID_LIKE
OS_ID_LIKE=""

# ===============================================================================
# Local cache of wxPython wheels built from source
# ===============================================================================
print_header "local wxPython wheel cache"

wheel_cache_tmp=$(mktemp -d)
# Runs a cache function with the network, uv and permission changes stubbed; the source tarball, wheel copy and lookup are real.
run_wheel_cache() {
    (
        export TMPDIR="${wheel_cache_tmp}"
        # shellcheck disable=SC2034  # read by functions sourced from the installer
        WXPYTHON_WHEEL_CACHE_DIR="${wheel_cache_tmp}/wxpython-wheels" UV_INSTALL_DIR="/uv" PSYCHOPY_DIR="/venv" \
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
            local out="" src
            while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
            src=$(mktemp -d)
            mkdir -p "${src}/wxpython-4.3.1" && touch "${src}/wxpython-4.3.1/pyproject.toml"
            tar -czf "${out}" -C "${src}" wxpython-4.3.1
        }
        log() {
            if [ "$1" = "/uv/uv" ]; then
                echo "UV: ${*:2}"
                if [ "$2" = "build" ]; then
                    local out=""
                    while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
                    touch "${out}/wxpython-4.3.1-cp310-cp310-linux_x86_64.whl"
                fi
                return 0
            fi
            "$@"
        }
        if "${1}"; then echo "RC=0"; else echo "RC=1"; fi
    )
}

output=$(run_wheel_cache install_wxpython_from_local_cache cachyos-rolling 3.10)
assert_eq "an empty cache skips the tier without calling uv" "RC=1" "${output}"

output=$(run_wheel_cache build_wxpython cachyos-rolling 3.10)
assert_contains "the source build produces a wheel file instead of installing the source directory" "${output}" "UV: build "
assert_contains "the source build installs the built wheel" "${output}" "UV: pip install ${wheel_cache_tmp}/"
assert_true "the built wheel is kept in the per-OS cache" -- \
    test -f "${wheel_cache_tmp}/wxpython-wheels/cachyos-rolling/wxpython-4.3.1-cp310-cp310-linux_x86_64.whl"

output=$(run_wheel_cache install_wxpython_from_local_cache cachyos-rolling 3.10)
assert_contains "a reinstall finds the kept wheel" "${output}" "RC=0"
assert_contains "a reinstall installs from the per-OS cache" "${output}" "--find-links ${wheel_cache_tmp}/wxpython-wheels/cachyos-rolling"
output=$(run_wheel_cache install_wxpython_from_local_cache cachyos-rolling 3.9)
assert_eq "a wheel for another Python is not used" "RC=1" "${output}"
output=$(run_wheel_cache install_wxpython_from_local_cache fedora-41 3.10)
assert_eq "a wheel built on another OS release is not used" "RC=1" "${output}"
rm -rf "${wheel_cache_tmp}"

# ===============================================================================
# get_latest_studio_version
# ===============================================================================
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
    # shellcheck disable=SC2154  # assigned through the nameref in get_latest_studio_version
    echo "${result_version}"
)
assert_eq "latest Studio skips pre-releases and releases without an AppImage" "2026.2.4" "${latest_studio}"

# ===============================================================================
# main() ignores exported option variables
# ===============================================================================
print_header "write_desktop"

# StartupWMClass must match the app_id GTK derives from argv[0], or taskbars show a generic icon.
desktop_wm_class() {
    (
        local tmp_dir
        tmp_dir=$(mktemp -d)
        sudo_wrapper() { "$@"; }
        STUDIO="$1" PSYCHOPY_VERSION="$2" PSYCHOPY_GIT_TAG=false PSYCHOPY_DIR=/opt/psychopy/test resources_dir="${tmp_dir}"
        write_desktop "${tmp_dir}" "" "test" "psychopy.png"
        grep '^StartupWMClass=' "${tmp_dir}/test.desktop"
        rm -rf "${tmp_dir}"
    )
}
assert_eq "pre-2026.2 classic launches the psychopy script" "StartupWMClass=psychopy" "$(desktop_wm_class false 2024.1.4)"
assert_eq "2026.2+ classic launches -m psychopy_app.psychopyApp" "StartupWMClass=psychopyApp.py" "$(desktop_wm_class false 2026.2.4)"
assert_eq "Studio keeps its own class" "StartupWMClass=psychopy" "$(desktop_wm_class true 2026.2.4)"

print_header "main environment isolation"

# OS detection is the first step after argument handling.
output=$(
    export PYTHON_VERSION="3.12.4" WXPYTHON_VERSION="4.2.0"
    check_connection() { :; }
    detect_os_version() { echo "REACHED_OS_DETECTION python='${PYTHON_VERSION}' studio='${STUDIO}'"; exit 0; }
    main --studio --non-interactive 2>&1
)
rc=$?
assert_eq "main --studio with exported PYTHON_VERSION gets past argument checks" "0" "${rc}"
assert_contains "exported PYTHON_VERSION is replaced by the default" "${output}" "python='${DEFAULT_OPTS[PYTHON_VERSION]}' studio='true'"

print_header "filter_installable_packages"

# shellcheck disable=SC2034,SC2154  # PKG_MANAGER is read and 'picked' is filled by the sourced installer
(
    PKG_MANAGER=pacman
    pacman() { printf '%s\n' gtk3 sdl2-compat pipewire-jack jack2; }
    is_package_installed() { [[ " ${INSTALLED_PKGS} " == *" $1 "* ]]; }
    log() { :; }

    INSTALLED_PKGS=""
    filter_installable_packages picked gtk3 sdl2-compat/sdl2 pipewire-jack/jack2 not-in-repo
    assert_eq "takes the first offered alternative and skips unknown names" "gtk3 sdl2-compat pipewire-jack" "${picked[*]}"

    INSTALLED_PKGS="jack2"
    filter_installable_packages picked pipewire-jack/jack2
    assert_eq "an installed alternative wins over an earlier offered one" "jack2" "${picked[*]}"

    INSTALLED_PKGS="sdl2"
    filter_installable_packages picked sdl2-compat/sdl2
    assert_eq "an installed alternative counts even if no repository offers it" "sdl2" "${picked[*]}"
    exit "${ERRORS}"
)
ERRORS=$((ERRORS + $?)); CHECKS=$((CHECKS + 3))

print_header "uv_pip_install"

# log stands in for uv: it appends the scripted output to the log and fails while UV_FAILURES lasts.
uv_retry_case() {
    (
        LOG_FILE="$(mktemp)"
        # shellcheck disable=SC2034  # read by the sourced uv_pip_install
        UV_INSTALL_DIR="/nonexistent"
        BUILD_DEPS_READY=false
        attempts=0
        log() {
            attempts=$((attempts + 1))
            if [ "${attempts}" -le "${UV_FAILURES}" ]; then
                echo "${UV_OUTPUT}" >>"${LOG_FILE}"
                return 1
            fi
            return 0
        }
        ensure_build_deps() { BUILD_DEPS_READY=true; }
        uv_pip_install somepkg
        rc=$?
        echo "rc=${rc} attempts=${attempts} build_deps=${BUILD_DEPS_READY}"
        rm -f "${LOG_FILE}"
    )
}
assert_eq "wheels suffice: one attempt, no build tools" "rc=0 attempts=1 build_deps=false" "$(UV_FAILURES=0 uv_retry_case)"
assert_eq "no usable wheel: installs build tools and retries" "rc=0 attempts=2 build_deps=true" "$(UV_FAILURES=1 UV_OUTPUT='Because all versions of pocketsphinx have no usable wheels' uv_retry_case)"
assert_eq "failed build: installs build tools and retries" "rc=0 attempts=2 build_deps=true" "$(UV_FAILURES=1 UV_OUTPUT='error: Failed to build `dukpy==0.2.3`' uv_retry_case)"
assert_eq "unrelated failure: no build tools, no retry" "rc=1 attempts=1 build_deps=false" "$(UV_FAILURES=1 UV_OUTPUT='error: Request failed after 3 retries' uv_retry_case)"

print_header "set_shared_permissions"

perm_dir="$(mktemp -d)"
mkdir -p "${perm_dir}/install/bin"
echo "data" >"${perm_dir}/install/data.txt"
echo "#!/bin/sh" >"${perm_dir}/install/bin/tool"
chmod 777 "${perm_dir}/install" "${perm_dir}/install/bin/tool"
chmod 666 "${perm_dir}/install/data.txt"
set_shared_permissions "${perm_dir}/install" recursive
assert_eq "directories are writable only by the owner" "755" "$(stat -c %a "${perm_dir}/install")"
assert_eq "data files are writable only by the owner" "644" "$(stat -c %a "${perm_dir}/install/data.txt")"
assert_eq "executables stay executable for everyone" "755" "$(stat -c %a "${perm_dir}/install/bin/tool")"
rm -rf "${perm_dir}"

print_header "venv name validation"

for bad_name in ".." "." "a/b"; do
    output=$(
        check_connection() { :; }
        main --venv-name="${bad_name}" --non-interactive 2>&1
    )
    assert_contains "--venv-name='${bad_name}' is rejected" "${output}" "must be a plain folder name"
done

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
assert_true  "matching published checksum passes" -- verify_case
RELEASE_JSON='{"assets":[{"name":"asset.whl","digest":"sha256:0000"}]}'
assert_false "mismatching published checksum fails" -- verify_case
RELEASE_JSON='{"assets":[]}'
assert_true  "no published checksum falls back to HTTPS only" -- verify_case
rm -f "${asset_file}"

print_header "removable_packages"

# Installed packages and what each depends on; 'other' was installed by the user and needs libB.
declare -A FAKE_DEPENDS=([other]="libB" [libA]="libC" [libB]="" [libC]="")
# Removal fails when a package staying installed depends on one being removed, like 'pacman -Rp' and 'rpm -e --test'.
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
assert_true  "apt lock file asks for sudo" -- needs_sudo 100 "E: Could not open lock file /var/lib/dpkg/lock-frontend - open (13: Permission denied)"
assert_true  "pacman root message asks for sudo" -- needs_sudo 1 "error: you cannot perform this operation unless you are root."
assert_false "a missing package is not a permission problem" -- needs_sudo 100 "E: Unable to locate package foo"
assert_false "success never asks for sudo" -- needs_sudo 0 ""

print_header "command_needs_root"

if [ "${EUID}" -ne 0 ]; then
    root_dir="$(mktemp -d)"
    assert_true  "the package manager needs root" -- bash -c "$(declare -f command_needs_root); PKG_MANAGER=apt-get; command_needs_root apt-get install x"
    assert_true  "a path under an unwritable directory needs root" -- command_needs_root mkdir -p /proc/psychopy/x
    assert_true  "writing into /etc from sh -c needs root" -- command_needs_root sh -c "printf x > /etc/x"
    assert_false "a path the user can write does not" -- command_needs_root mkdir -p "${root_dir}/new/dir"
    rm -rf "${root_dir}"
else
    echo "Skipped: running as root."
fi

print_header "start_psychopy and its manifest"

# Builds a fake installation like the installer does, with a desktop entry and PATH link to it and foreign ones that must survive.
# shellcheck disable=SC2034  # read by the sourced installer functions
make_fake_install() {
    (
        INSTALL_DIR="$1" PSYCHOPY_DIR="$1/$2"
        PKG_MANAGER=none STUDIO=false PSYCHOPY_VERSION=2024.2.4 PSYCHOPY_GIT_TAG=false
        TARGET_USERS=("$(id -un)") PACKAGES_INSTALLED_BY_SCRIPT=()
        DESKTOP_FILES=("${INSTALL_DIR}/apps/$2.desktop" "${INSTALL_DIR}/apps/foreign.desktop")
        PSYCHOPY_LAUNCHER_LINK=("${INSTALL_DIR}/bin/$2" "${INSTALL_DIR}/bin/foreign")
        set_shared_permissions() { :; }
        mkdir -p "${PSYCHOPY_DIR}/.venv/bin" "${INSTALL_DIR}/.uv" "${INSTALL_DIR}/.python" "${INSTALL_DIR}/apps" "${INSTALL_DIR}/bin" "${INSTALL_DIR}/elsewhere"
        printf '#!/bin/bash\necho "FAKE_PSYCHOPY $*"\n' >"${PSYCHOPY_DIR}/.venv/bin/psychopy"
        chmod +x "${PSYCHOPY_DIR}/.venv/bin/psychopy"
        create_start_psychopy_wrapper
        resources_dir="${PSYCHOPY_DIR}/Resources"
        write_desktop "${INSTALL_DIR}/apps" "--no-splash" "$2" "psychopy.png"
        printf '[Desktop Entry]\nExec=%s/elsewhere/start_psychopy\nTryExec=%s/elsewhere/start_psychopy\n' "${INSTALL_DIR}" "${INSTALL_DIR}" >"${INSTALL_DIR}/apps/foreign.desktop"
        ln -sf "${PSYCHOPY_DIR}/start_psychopy" "${INSTALL_DIR}/bin/$2"
        ln -sf "${INSTALL_DIR}/elsewhere" "${INSTALL_DIR}/bin/foreign"
    )
}

# sudo that always refuses and a groupdel that only reports, so uninstall tests never touch the real group or /etc.
fake_bin="$(mktemp -d)"
printf '#!/bin/sh\nexit 1\n' >"${fake_bin}/sudo"
printf '#!/bin/sh\necho "GROUPDEL $*"\n' >"${fake_bin}/groupdel"
chmod +x "${fake_bin}/sudo" "${fake_bin}/groupdel"

# Quotes, a dollar sign and spaces in the path used to break the generated script or get expanded when it ran.
wrapper_root="$(mktemp -d)"
odd_dir="${wrapper_root}/lab \"A\" \$HOME dir"
make_fake_install "${odd_dir}" "PsychoPy-test"
odd_wrapper="${odd_dir}/PsychoPy-test/start_psychopy"

assert_true "start_psychopy is valid bash" -- bash -n "${odd_wrapper}"
if command -v shellcheck >/dev/null 2>&1; then
    assert_true "start_psychopy passes shellcheck" -- shellcheck "${odd_wrapper}"
fi
assert_eq "start_psychopy carries the shared removal logic" "1" "$(grep -c '^removable_packages ()' "${odd_wrapper}")"
assert_eq "start_psychopy is identical for every installation" "" "$(grep -F "${odd_dir}" "${odd_wrapper}")"
assert_contains "the manifest records the launcher" "$(cat "${odd_dir}/PsychoPy-test/.install_manifest")" $'\nlauncher=psychopy\n'
# shellcheck disable=SC2016,SC2034  # the installer's own line is matched literally
assert_contains "start_psychopy looks for the installer's package list" "$(cat "${odd_wrapper}")" "/$(basename "$(UNIVERSAL_PKG_FILE=x; INSTALL_DIR=/x; grep -o 'UNIVERSAL_PKG_FILE="${INSTALL_DIR}/[^"]*"' "${INSTALLER}" | head -n1 | sed 's/.*\/\([^"]*\)"/\1/')")\""
assert_contains "start_psychopy launches PsychoPy from a path with quotes and \$" "$("${odd_wrapper}" -v 2>&1)" "FAKE_PSYCHOPY -v"
if command -v desktop-file-validate >/dev/null 2>&1; then
    assert_true "the desktop entry for a path with quotes and \$ is valid" -- desktop-file-validate "${odd_dir}/apps/PsychoPy-test.desktop"
fi

# A second installation in the same directory still needs the shared uv, Python, group and limits file.
make_fake_install "${odd_dir}" "PsychoPy-other"
output=$(PATH="${fake_bin}:${PATH}" "${odd_wrapper}" --uninstall --non-interactive=y 2>&1)
assert_contains "uninstall completes" "${output}" "Uninstallation complete."
assert_false "the installation directory is gone" -- test -e "${odd_dir}/PsychoPy-test"
assert_true "the other installation is untouched" -- test -x "${odd_dir}/PsychoPy-other/start_psychopy"
assert_true "uv stays while another installation uses it" -- test -d "${odd_dir}/.uv"
assert_true "the uv Python stays while another installation uses it" -- test -d "${odd_dir}/.python"
assert_false "the psychopy group stays while another installation uses it" -- grep -q "GROUPDEL" <<<"${output}"
assert_false "its desktop entry is removed" -- test -e "${odd_dir}/apps/PsychoPy-test.desktop"
assert_false "its PATH link is removed" -- test -L "${odd_dir}/bin/PsychoPy-test"
assert_true "an entry that starts something else stays" -- test -e "${odd_dir}/apps/foreign.desktop"
assert_true "a link that points elsewhere stays" -- test -L "${odd_dir}/bin/foreign"
assert_eq "the /tmp copy of the uninstaller is cleaned up" "" "$(find /tmp -maxdepth 1 -name 'psychopy_uninstaller.*' -newer "${odd_dir}/PsychoPy-other/start_psychopy" 2>/dev/null)"

# The last installation takes the shared files with it.
output=$(PATH="${fake_bin}:${PATH}" "${odd_dir}/PsychoPy-other/start_psychopy" --uninstall --non-interactive=y 2>&1)
assert_false "uv goes with the last installation" -- test -e "${odd_dir}/.uv"
assert_false "the uv Python goes with the last installation" -- test -e "${odd_dir}/.python"
assert_contains "the psychopy group goes with the last installation" "${output}" "GROUPDEL psychopy"

# Mode 'n' is a reinstall: only this installation's own files go.
make_fake_install "${wrapper_root}/reinstall" "PsychoPy-test"
PATH="${fake_bin}:${PATH}" "${wrapper_root}/reinstall/PsychoPy-test/start_psychopy" --uninstall --non-interactive=n >/dev/null 2>&1
assert_false "a reinstall removes the installation" -- test -e "${wrapper_root}/reinstall/PsychoPy-test"
assert_true "a reinstall keeps uv" -- test -d "${wrapper_root}/reinstall/.uv"

# The relocated uninstaller is told which directory to remove; it must refuse one that isn't an installation.
mkdir -p "${wrapper_root}/precious"
touch "${wrapper_root}/precious/start_psychopy"
make_fake_install "${wrapper_root}/guard" "PsychoPy-test"
output=$(_PSYCHOPY_UNINSTALL_DIR="${wrapper_root}/precious" PATH="${fake_bin}:${PATH}" "${wrapper_root}/guard/PsychoPy-test/start_psychopy" --uninstall --non-interactive=y 2>&1)
assert_contains "a directory without a manifest is refused" "${output}" "not a PsychoPy installation"
assert_true "the refused directory is untouched" -- test -e "${wrapper_root}/precious/start_psychopy"

rm -rf "${wrapper_root}" "${fake_bin}"

# ===============================================================================
# Regression guards for installer hygiene fixes
# ===============================================================================
print_header "Regression guards"

((CHECKS++))
if declare -p CURL_RETRY_OPTS CURL_DOWNLOAD_OPTS &>/dev/null; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: CURL_RETRY_OPTS and CURL_DOWNLOAD_OPTS are defined"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: CURL_RETRY_OPTS and CURL_DOWNLOAD_OPTS are defined"
    ((ERRORS++))
fi

((CHECKS++))
# Every real curl call should use one of the shared retry option arrays.
bare_curls=$(grep -nE '(^|[^_])curl (-|"https?)' "${INSTALLER}" \
    | grep -v 'command -v curl' \
    | grep -v 'CURL_RETRY_OPTS\|CURL_DOWNLOAD_OPTS' \
    | grep -v 'script_deps=' \
    | grep -v 'log_message' || true)
if [ -z "${bare_curls}" ]; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: no curl invocations bypass the shared retry/timeout options"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: found curl invocations without retry/timeout options:"
    echo "${bare_curls}"
    ((ERRORS++))
fi

((CHECKS++))
if grep -q 'df -B1G --output=avail /tmp' "${INSTALLER}"; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: build_wxpython checks free (not total) /tmp space"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: build_wxpython checks free (not total) /tmp space"
    ((ERRORS++))
fi

((CHECKS++))
if ! grep -q 'UNIVERSIAL_PKG_FILE' "${INSTALLER}"; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: UNIVERSIAL_PKG_FILE typo has not regressed"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: UNIVERSIAL_PKG_FILE typo has not regressed"
    ((ERRORS++))
fi

((CHECKS++))
if ! grep -qE '^\s+[a-zA-Z_][a-zA-Z0-9_]*\(\) \{' "${INSTALLER}"; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: no nested function definitions (all hoisted to top level)"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: no nested function definitions (all hoisted to top level)"
    ((ERRORS++))
fi

((CHECKS++))
if grep -q 'STUDIO}" = false \] && \[\[ ${options} != \*"Install font packages"' "${INSTALLER}"; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: GUI fonts inference is gated on classic installs (Studio must not get --no-fonts)"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: GUI fonts inference is gated on classic installs (Studio must not get --no-fonts)"
    ((ERRORS++))
fi

((CHECKS++))
if grep -q 'BASH_SOURCE\[0\]}" || "${BASH_SOURCE\[0\]}" == "${0}"' "${INSTALLER}"; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: entry-point guard still runs main for 'curl | bash'"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: entry-point guard still runs main for 'curl | bash'"
    ((ERRORS++))
fi

((CHECKS++))
if ! grep -qE '^\s*eval ' "${INSTALLER}"; then
    echo -e "${GREEN}${PASS_SYMBOL} PASS${NC}: no eval usage"
else
    echo -e "${RED}${FAIL_SYMBOL} FAIL${NC}: no eval usage"
    ((ERRORS++))
fi

print_header "main ordering"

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
assert_contains "--help shows the usage" "${output}" "Usage:"
assert_false "--help needs no network check" -- grep -q "CHECKED_CONNECTION" <<<"${output}"

# A version that doesn't exist must stop the run before the group, limits file or install directory are touched.
# shellcheck disable=SC2034  # read by the sourced main
output=$(
    check_connection() { :; }
    detect_os_version() { OS_VERSION_FULL="test"; }
    detect_package_manager() { PKG_MANAGER="apt-get"; }
    curl() { return 22; }
    setup_psychopy_group_and_limits() { echo "CHANGED_SYSTEM"; }
    prepare_psychopy_directory() { echo "CHANGED_SYSTEM"; }
    main --psychopy-version=0.0.0 --non-interactive 2>&1
)
assert_contains "an unknown PsychoPy version is rejected" "${output}" "not found on PyPI"
assert_false "an unknown PsychoPy version changes nothing on the system" -- grep -q "CHANGED_SYSTEM" <<<"${output}"

# Refusing to overwrite an existing installation must also leave the group and limits file alone.
existing_root="$(mktemp -d)"
mkdir -p "${existing_root}/existing"
# shellcheck disable=SC2034  # read by the sourced main
output=$(
    check_connection() { :; }
    detect_os_version() { OS_VERSION_FULL="test"; }
    detect_package_manager() { PKG_MANAGER="apt-get"; }
    check_pypi_for_version() { :; }
    check_pypi_python_compatibility() { :; }
    setup_psychopy_group_and_limits() { echo "CHANGED_SYSTEM"; }
    prepare_psychopy_directory() { echo "CHANGED_SYSTEM"; }
    main --psychopy-version=2024.2.4 "--install-dir=${existing_root}" --venv-name=existing --non-interactive 2>&1
)
assert_contains "an existing installation is not overwritten without --force-overwrite" "${output}" "already exists"
assert_false "declining the overwrite changes nothing on the system" -- grep -q "CHANGED_SYSTEM" <<<"${output}"
rm -rf "${existing_root}"

# Installing git, curl or jq records them in the install directory, which creates it; it must still count as new.
# shellcheck disable=SC2016,SC2034  # '~' is meant literally; read by the sourced main
output=$(
    check_connection() { :; }
    detect_os_version() { echo "DIR=${INSTALL_DIR} EXISTED=${INSTALL_DIR_EXISTED}"; exit 0; }
    main '--install-dir=~/no-such-psychopy-dir/' --non-interactive 2>&1
)
assert_contains "the install directory is expanded and checked before anything is installed" "${output}" "DIR=${HOME}/no-such-psychopy-dir EXISTED=false"
new_dir_root="$(mktemp -d)"
output=$(
    INSTALL_DIR="${new_dir_root}" PSYCHOPY_DIR="${new_dir_root}/p" INSTALL_DIR_EXISTED=false
    set_shared_permissions() { echo "SHARED $1 $2"; }
    prepare_psychopy_directory
)
assert_contains "an install directory created during this run is handed to the user as a whole" "${output}" "SHARED ${new_dir_root} recursive"
rm -rf "${new_dir_root}"

print_header "install_packages records only what it asked for"

# The install pulls in a dependency (systemd) along with the two requested packages; only those two may be recorded for removal.
# shellcheck disable=SC2016  # expanded by the inner shell
output=$(bash -c '
    source "$1"
    LOG_FILE=/dev/null PKG_MANAGER=apt-get CLEANUP=false
    INSTALLED="base"
    filter_installable_packages() { local -n out=$1; shift; out=("$@"); }
    is_package_installed() { [[ " ${INSTALLED} " == *" $1 "* ]]; }
    list_installed_packages() { printf "%s\n" ${INSTALLED} | sort; }
    sudo_wrapper() { INSTALLED="${INSTALLED} libfoo libbar systemd"; }
    save_installed_packages() { echo "SAVED $*"; }
    log_message() { :; }
    install_packages psychopy_deps libfoo libbar
    echo "MANIFEST ${PACKAGES_INSTALLED_BY_SCRIPT[*]}"
' _ "${INSTALLER}")
assert_contains "requested packages are recorded" "${output}" "SAVED libbar libfoo"
assert_false "a dependency pulled in along the way is not recorded" -- grep -q "systemd" <<<"${output}"

print_header "write_pip_constraints"

constraints_case() {
    (
        WORK_DIR="$(mktemp -d)"
        PSYCHOPY_VERSION="$1" PYTHON_VERSION="$2"
        write_pip_constraints
        tr '\n' ' ' <"${UV_CONSTRAINT}"
        rm -rf "${WORK_DIR}"
    )
}
assert_eq "current PsychoPy only caps setuptools" "setuptools<82 " "$(constraints_case 2026.2.5 3.10)"
assert_eq "old PsychoPy on Python 3.8 pins numpy, pandas and ffpyplayer" "setuptools<82 numpy<2 pandas<2 ffpyplayer==4.5.2 " "$(constraints_case 2022.2.5 3.8)"
assert_eq "Python 3.9 keeps numpy<2" "setuptools<82 numpy<2 " "$(constraints_case 2024.2.4 3.9.13)"

print_header "uv download"

assert_eq "x86_64 maps to uv's glibc build" "x86_64-unknown-linux-gnu" "$(uname() { echo x86_64; }; uv_target)"
assert_false "unknown architectures are refused" -- bash -c "source '${INSTALLER}'; uname() { echo mips; }; uv_target"
# shellcheck disable=SC2034  # read by the sourced install_uv
output=$(
    WORK_DIR="$(mktemp -d)"
    UV_INSTALL_DIR="${WORK_DIR}/.uv"
    log() { "$@"; }
    curl() {
        local out=""
        while [ $# -gt 0 ]; do [ "$1" = "-o" ] && out="$2"; shift; done
        [ -n "${out}" ] && echo "tampered" >"${out}"
        return 0
    }
    github_asset_sha256() { printf '%064d\n' 0; }
    install_uv 2>&1
    echo "rc=$?"
)
assert_contains "a uv archive that doesn't match its checksum is refused" "${output}" "Checksum mismatch"

print_header "shared helpers"

assert_eq "python_abi of a minor version" "cp310" "$(python_abi 3.10)"
assert_eq "python_abi of a patch version" "cp39" "$(python_abi 3.9.13)"
assert_eq "Python 3.9 defaults to the legacy wxPython" "${WXPYTHON_LEGACY_VERSION}" "$(default_wxpython_version 3.9.13)"
assert_eq "Python 3.10 defaults to the current wxPython" "${DEFAULT_OPTS[WXPYTHON_VERSION]}" "$(default_wxpython_version 3.10)"
assert_false "Python 3.10 is not legacy (3.1 prefix must not match)" -- is_legacy_python 3.10
assert_eq "option_flag turns an option name into its flag" "--remove-psychopy-settings" "$(option_flag REMOVE_PSYCHOPY_SETTINGS)"
assert_eq "a system's wheel page drops dashes and dots" "opensuseleap16" "$(wheel_page_name opensuse-leap-16)"
assert_eq "the el-9 wheel page" "el9" "$(wheel_page_name el-9)"
# shellcheck disable=SC2034  # read by the sourced install_wxpython_from_github
assert_eq "the release step tries the page of this system, then of the one it is based on" \
    "${WHEEL_PAGES_URL}/v${SCRIPT_VERSION}/linuxmint22/ ${WHEEL_PAGES_URL}/v${SCRIPT_VERSION}/ubuntu24/" \
    "$(OS_VERSION=linuxmint-22 OS_ID=linuxmint OS_ID_LIKE="ubuntu debian" OS_UBUNTU_BASE=24.04 OS_DEBIAN_BASE=""
        install_wxpython_wheel() { printf '%s ' "$3"; return 1; }
        install_wxpython_from_github | xargs)"
assert_eq "package_command builds the apt-get install command" "apt-get install -y -qq --no-remove --no-install-recommends" \
    "$(PKG_MANAGER=apt-get; package_command cmd install; echo "${cmd[*]}")"
assert_false "package_command refuses an unknown package manager" -- bash -c "source '${INSTALLER}'; PKG_MANAGER=none; package_command cmd remove"

print_header "install_wxpython wheel sources"

# Records which source install_wxpython tries, in order; FIRST_WORKING names the first one that succeeds.
wx_order_case() {
    (
        tried=()
        UV_INSTALL_DIR="$(mktemp -d)"
        printf '#!/bin/sh\nexit 0\n' >"${UV_INSTALL_DIR}/uv" && chmod +x "${UV_INSTALL_DIR}/uv"
        # shellcheck disable=SC2034  # read by the sourced install_wxpython
        WXPYTHON_VERSION=4.3.2 BUILD_WXPYTHON="${FORCE_BUILD:-false}" WXPYTHON_WHEEL_INDEX="${WHEEL_INDEX:-}" NON_INTERACTIVE=true OS_VERSION_LINK=ubuntu-24.04
        try() { tried+=("$1"); [ "$1" = "${FIRST_WORKING}" ]; }
        resolve_pypi_version() { :; }
        check_pypi_python_compatibility() { :; }
        wxpython_loads() { :; }
        check_wxpython_webview() { :; }
        suggest_wxpython_wheel_index() { :; }
        install_wxpython_from_index() { try index; }
        install_wxpython_from_local_cache() { try cache; }
        install_wxpython_wheel() { if [ "$1" = PyPI ]; then try pypi; else try extras; fi; }
        install_wxpython_from_github() { try github; }
        build_wxpython() { try build; }
        install_wxpython
        echo "${tried[*]}"
        rm -rf "${UV_INSTALL_DIR}"
    )
}
assert_eq "no wheel anywhere: every source in order, then a source build" "cache pypi extras github build" "$(FIRST_WORKING=none wx_order_case)"
assert_eq "a given wheel index is tried first" "index cache pypi extras github build" "$(WHEEL_INDEX=https://x/ FIRST_WORKING=none wx_order_case)"
assert_eq "the first source that works ends the search" "cache pypi extras" "$(FIRST_WORKING=extras wx_order_case)"
assert_eq "--build-wxpython skips the wheels" "build" "$(FORCE_BUILD=true FIRST_WORKING=none wx_order_case)"

# No wheel anywhere and the user is asked: ANSWER is the reply to the first prompt, PICKED what the folder picker returns ("cancel" fails it).
# shellcheck disable=SC2034  # read by the sourced install_wxpython
wx_prompt_case() {
    (
        UV_INSTALL_DIR="$(mktemp -d)"
        printf '#!/bin/sh\nexit 0\n' >"${UV_INSTALL_DIR}/uv" && chmod +x "${UV_INSTALL_DIR}/uv"
        WXPYTHON_VERSION=4.3.2 BUILD_WXPYTHON=false NON_INTERACTIVE=false WXPYTHON_WHEEL_INDEX="" PSYCHOPY_DIR=/opt/psychopy/x
        resolve_pypi_version() { :; }
        check_pypi_python_compatibility() { :; }
        wxpython_loads() { :; }
        check_wxpython_webview() { :; }
        suggest_wxpython_wheel_index() { :; }
        install_wxpython_from_local_cache() { return 1; }
        install_wxpython_wheel() { return 1; }
        install_wxpython_from_github() { return 1; }
        prompt_user() { echo "${ANSWER}"; }
        select_wxpython_wheel_index() { [ "${PICKED}" = "cancel" ] && return 1; echo "${PICKED}"; }
        install_wxpython_from_index() { echo "INDEX $1"; }
        build_wxpython() { echo "BUILD"; }
        log_message() { case "$1" in ERROR:*) echo "STOPPED"; exit 1 ;; esac; }
        install_wxpython
    ) 2>&1 | tr '\n' ' ' | xargs
}
assert_eq "'Build from source' builds" "BUILD" "$(ANSWER="Build from source" wx_prompt_case)"
assert_eq "'Cancel installation' stops without building" "STOPPED" "$(ANSWER="Cancel installation" wx_prompt_case)"
assert_eq "a picked index is installed" "INDEX https://x/" "$(ANSWER="Select wheel index" PICKED="https://x/" wx_prompt_case)"
assert_eq "'Build from source' in the folder picker builds" "BUILD" "$(ANSWER="Select wheel index" PICKED="" wx_prompt_case)"
assert_eq "'Cancel installation' in the folder picker stops without building" "STOPPED" "$(ANSWER="Select wheel index" PICKED="cancel" wx_prompt_case)"

# ===============================================================================
# Summary
# ===============================================================================
echo -e "\n${BOLD}Summary:${NC}"
if [ "${ERRORS}" -eq 0 ]; then
    echo -e "${GREEN}${BOLD}All ${CHECKS} checks passed successfully!${NC}"
else
    echo -e "${RED}${BOLD}${ERRORS} out of ${CHECKS} checks failed.${NC}"
    exit 1
fi
