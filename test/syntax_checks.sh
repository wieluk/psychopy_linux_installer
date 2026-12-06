#!/bin/bash
# Static checks of the installer and the CI scripts; shellcheck also catches syntax errors.

cd "$(git rev-parse --show-toplevel)" || exit 1
RED='\033[0;31m' GREEN='\033[0;32m' BLUE='\033[0;34m' BOLD='\033[1m' NC='\033[0m'
[[ -t 1 ]] || RED='' GREEN='' BLUE='' BOLD='' NC=''
ERRORS=0
CHECKS=0

# check DESCRIPTION COMMAND...
check() {
    local description="${1}"
    shift
    echo -e "\n${BLUE}${BOLD}${description}${NC}"
    CHECKS=$((CHECKS + 1))
    if "${@}"; then
        echo -e "${GREEN}PASS${NC}: ${description}"
    else
        echo -e "${RED}FAIL${NC}: ${description}"
        ERRORS=$((ERRORS + 1))
    fi
}

# The installer writes every variable in braces; $PATH and $name are jq/awk, not shell.
# shellcheck disable=SC2016  # the pattern is matched literally
no_unbraced_variables() {
    ! grep -nHP '\$(?!\{)(?!(PATH|name)\b)[a-zA-Z_][a-zA-Z0-9_]*' psychopy_linux_installer
}
no_nested_functions() {
    ! grep -nHE '^\s+[a-zA-Z_][a-zA-Z0-9_]*\(\) \{' psychopy_linux_installer
}
no_eval() {
    ! grep -nHE '^\s*eval ' psychopy_linux_installer
}
# Without the shared retry and timeout options one network hiccup fails the install.
no_bare_curl() {
    ! grep -nHE '(^|[^_])curl (-|"https?)' psychopy_linux_installer |
        grep -v -e 'command -v curl' -e 'CURL_RETRY_OPTS' -e 'CURL_DOWNLOAD_OPTS' -e 'script_deps=' -e 'log_message'
}

# The installer ignores a GUI binary that speaks another protocol, so the two constants must change together.
gui_protocol_matches() {
    local installer gui
    installer=$(sed -n 's/^GUI_PROTOCOL=\([0-9]*\)$/\1/p' psychopy_linux_installer)
    gui=$(sed -n 's/^pub const PROTOCOL: u32 = \([0-9]*\);$/\1/p' gui/src/protocol.rs)
    if [ -z "${installer}" ] || [ "${installer}" != "${gui}" ]; then
        echo "GUI_PROTOCOL is '${installer}' in the installer but '${gui}' in gui/src/protocol.rs"
        return 1
    fi
}

check "ShellCheck" shellcheck -x psychopy_linux_installer .github/scripts/*.sh test/*.sh
check "Bashate" bashate --ignore E006 psychopy_linux_installer .github/scripts/*.sh test/*.sh
check "Spelling" codespell psychopy_linux_installer README.md .github test
check "Variables in braces" no_unbraced_variables
check "No nested functions" no_nested_functions
check "No eval" no_eval
check "curl uses the shared retry options" no_bare_curl
check "GUI protocol matches" gui_protocol_matches

echo -e "\n${BOLD}Summary:${NC}"
if [ "${ERRORS}" -ne 0 ]; then
    echo -e "${RED}${BOLD}${ERRORS} of ${CHECKS} checks failed.${NC}"
    exit 1
fi
echo -e "${GREEN}${BOLD}All ${CHECKS} checks passed.${NC}"
