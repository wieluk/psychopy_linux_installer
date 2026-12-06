#!/bin/bash
# Builds the --gui binary for a release, checks that it runs on every supported distribution, and packs it.
#
# Usage: gui_build.sh ARCH OUT_DIR
#   Run in a manylinux_2_28 container, so the binary needs nothing newer than glibc 2.28.
#   Writes OUT_DIR/psychopy_linux_installer_gui-ARCH.gz and its .sha256.
set -euo pipefail
arch="${1:?architecture, e.g. x86_64}"
out="$(realpath -m "${2:?output directory}")"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
asset="psychopy_linux_installer_gui-${arch}"
max_glibc="2.28"

if ! command -v cargo >/dev/null 2>&1; then
    curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --component rustfmt,clippy
    # shellcheck source=/dev/null
    . "${HOME}/.cargo/env"
fi

cd "${repo}/gui"
cargo fmt --check
cargo clippy --locked --all-targets -- -D warnings
cargo test --locked
cargo build --release --locked
bin="${CARGO_TARGET_DIR:-target}/release/psychopy_linux_installer_gui"

# The display server's libraries are loaded at runtime; linking any of them would tie the binary to one distribution.
unexpected=$(readelf -d "${bin}" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' |
    grep -vxE 'libc\.so\.6|libm\.so\.6|libgcc_s\.so\.1|libpthread\.so\.0|libdl\.so\.2|librt\.so\.1|ld-linux.*' || true)
if [ -n "${unexpected}" ]; then
    echo "ERROR: The GUI links libraries other than glibc's: ${unexpected//$'\n'/, }" >&2
    exit 1
fi
newest=$(objdump -T "${bin}" | grep -o 'GLIBC_[0-9.]*' | sed 's/GLIBC_//' | sort -uV | tail -n1)
if [ "$(printf '%s\n' "${newest}" "${max_glibc}" | sort -V | tail -n1)" != "${max_glibc}" ]; then
    echo "ERROR: The GUI needs glibc ${newest}; it may need at most ${max_glibc}." >&2
    exit 1
fi

# The installer refuses a binary that speaks another protocol, so a mismatch would silently disable the GUI.
installer_protocol=$(sed -n 's/^GUI_PROTOCOL=\([0-9]*\)$/\1/p' "${repo}/psychopy_linux_installer")
if [ "$("${bin}" --protocol)" != "${installer_protocol}" ]; then
    echo "ERROR: The GUI speaks protocol $("${bin}" --protocol), the installer expects ${installer_protocol}." >&2
    exit 1
fi

mkdir -p "${out}"
gzip -9 -n -c "${bin}" >"${out}/${asset}.gz"
(cd "${out}" && sha256sum "${asset}.gz" >"${asset}.gz.sha256")
echo "Built ${asset}.gz: $(du -h "${out}/${asset}.gz" | cut -f1), glibc ${newest}, links: $(readelf -d "${bin}" | sed -n 's/.*\[\(.*\)\]/\1/p' | tr '\n' ' ')"
