#!/bin/bash
# Prints the test matrices of reusable_test.yaml as the step outputs 'ubuntu' (hosted VMs) and 'containers'.
#
# Usage: test_matrix.sh MODE
#   quick    every system once with the newest PsychoPy, plus Studio and the requirements files
#   build    the same systems with --build-wxpython, before release wheels are built
#   normal   also older Python and PsychoPy versions, PsychoPy 2026.1/2026.2, Python 3.11 and Linux Mint
set -euo pipefail
mode="${1:-normal}"

ubuntu_vms=(ubuntu-26.04 ubuntu-24.04 ubuntu-22.04)
container_images=(debian:stable fedora:latest archlinux:latest opensuse/leap:latest)
[ "${mode}" = "quick" ] || container_images+=(debian:oldstable)

# "Python PsychoPy" pairs; PsychoPy from 2025 on needs Python 3.10 or newer.
versions=("3.10 latest")
if [ "${mode}" = "normal" ]; then
    versions+=("3.10 2024.1.4" "3.10 2023.2.3" "3.9 2024.1.4" "3.9 2023.2.3" "3.8 2024.1.4" "3.8 2023.2.3")
fi

# entry NAME RUNS_ON IMAGE KIND VERSION ARGS [REQ_FILE] [PRETEND]
entry() {
    jq -cn --arg name "$1" --arg runs_on "$2" --arg image "$3" --arg kind "$4" --arg version "$5" --arg args "$6" \
        --arg req_file "${7:-}" --arg pretend "${8:-}" \
        '{name: $name, runs_on: $runs_on, image: $image, kind: $kind, version: $version, args: $args, req_file: $req_file, pretend: $pretend}'
}

# classic SYSTEM RUNS_ON IMAGE PYTHON PSYCHOPY [EXTRA_ARGS] [PRETEND]
classic() {
    local args="--python-version=$4 --psychopy-version=$5 --additional-packages=pytest ${6:-}"
    [ "${mode}" = "build" ] && args+=" --build-wxpython"
    entry "$1, Python $4, PsychoPy $5${6:+ ($6)}" "$2" "$3" classic "$5" "${args}" "" "${7:-}"
}

ubuntu=()
containers=()
for vm in "${ubuntu_vms[@]}"; do
    for pair in "${versions[@]}"; do
        read -r python psychopy <<<"${pair}"
        ubuntu+=("$(classic "${vm}" "${vm}" "" "${python}" "${psychopy}")")
    done
done
for image in "${container_images[@]}"; do
    for pair in "${versions[@]}"; do
        read -r python psychopy <<<"${pair}"
        containers+=("$(classic "${image}" ubuntu-latest "${image}" "${python}" "${psychopy}")")
    done
done

if [ "${mode}" = "normal" ]; then
    # 2026.1 offers Studio, 2026.2 splits the GUI into psychopy_app, and Python 3.11 needs PsychoPy 2025.2 or newer.
    ubuntu+=("$(classic ubuntu-24.04 ubuntu-24.04 "" 3.10 2026.1.3)")
    ubuntu+=("$(classic ubuntu-24.04 ubuntu-24.04 "" 3.10 2026.2.0 --psychopy-app-version=2026.2.0)")
    ubuntu+=("$(classic ubuntu-24.04 ubuntu-24.04 "" 3.11 latest)")
    # Linux Mint gets no wheels of its own and must find its Ubuntu base's.
    containers+=("$(classic linuxmint-22 ubuntu-latest ubuntu:24.04 3.10 latest "" linuxmint-22)")
    containers+=("$(classic linuxmint-22 ubuntu-latest ubuntu:24.04 3.9 2024.1.4 "" linuxmint-22)")
fi

if [ "${mode}" != "build" ]; then
    ubuntu+=("$(entry "ubuntu-26.04, PsychoPy Studio" ubuntu-26.04 "" studio "" "--studio")")
    for file in test_windows_requirements.txt test_linux_requirements.txt; do
        ubuntu+=("$(entry "ubuntu-26.04, ${file}" ubuntu-26.04 "" requirements "" \
            "--requirements-file=.github/psychopy_tests/${file} --additional-packages=pytest" ".github/psychopy_tests/${file}")")
    done
fi

echo "ubuntu=$(printf '%s\n' "${ubuntu[@]}" | jq -cs .)"
echo "containers=$(printf '%s\n' "${containers[@]}" | jq -cs .)"
