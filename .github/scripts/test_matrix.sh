#!/bin/bash
# Prints the test matrices of reusable_test.yaml as the step outputs 'ubuntu' (hosted VMs) and 'containers'.
#
# Usage: test_matrix.sh MODE
#   quick    every system once with the newest PsychoPy, plus Studio and the requirements files
#   build    every system with --build-wxpython, before the release wheels are built
#   normal   the release wheels on every system with older PsychoPy versions too, plus PsychoPy 2026.1/2026.2,
#            Python 3.11, the Python 3.8/3.9 legacy wheels and Linux Mint
set -euo pipefail
mode="${1:-normal}"

# The systems the release builds wheels for (reusable_build.yaml).
ubuntu_vms=(ubuntu-26.04 ubuntu-24.04 ubuntu-22.04)
container_images=(debian:stable fedora:latest archlinux:latest opensuse/leap:latest)
[ "${mode}" = "quick" ] || container_images+=(debian:oldstable fedora:44 almalinux:9 almalinux:10)

# Python 3.10 is the installer's default, so it is what the release wheels are built for.
psychopy_versions=(latest)
[ "${mode}" = "normal" ] && psychopy_versions+=(2024.1.4 2023.2.3)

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
    for psychopy in "${psychopy_versions[@]}"; do
        ubuntu+=("$(classic "${vm}" "${vm}" "" 3.10 "${psychopy}")")
    done
done
for image in "${container_images[@]}"; do
    for psychopy in "${psychopy_versions[@]}"; do
        containers+=("$(classic "${image}" ubuntu-latest "${image}" 3.10 "${psychopy}")")
    done
done

if [ "${mode}" = "normal" ]; then
    # 2026.1 offers Studio, 2026.2 splits the GUI into psychopy_app.
    ubuntu+=("$(classic ubuntu-24.04 ubuntu-24.04 "" 3.10 2026.1.3)")
    ubuntu+=("$(classic ubuntu-24.04 ubuntu-24.04 "" 3.10 2026.2.0 --psychopy-app-version=2026.2.0)")
    # Other Python versions have no release wheels and build wxPython from source, so each is tested once.
    ubuntu+=("$(classic ubuntu-24.04 ubuntu-24.04 "" 3.11 latest)")
    # Python 3.8/3.9 (PsychoPy up to 2024) get wxPython 4.2.1 wheels from extras.wxpython.org on Ubuntu 22.04, and build it elsewhere.
    ubuntu+=("$(classic ubuntu-22.04 ubuntu-22.04 "" 3.8 2023.2.3)")
    ubuntu+=("$(classic ubuntu-22.04 ubuntu-22.04 "" 3.9 2024.1.4)")
    containers+=("$(classic debian:stable ubuntu-latest debian:stable 3.9 2024.1.4)")
    # Rocky Linux gets no wheels of its own and must find the el-9 wheel built on AlmaLinux.
    containers+=("$(classic rockylinux-9 ubuntu-latest rockylinux/rockylinux:9 3.10 latest)")
    # Linux Mint gets no wheels of its own and must find its Ubuntu base's.
    containers+=("$(classic linuxmint-22 ubuntu-latest ubuntu:24.04 3.10 latest "" linuxmint-22)")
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
