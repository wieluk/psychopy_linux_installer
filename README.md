# PsychoPy Installation Script for Linux

[![GitHub Release](https://img.shields.io/github/v/release/wieluk/psychopy_linux_installer)](https://github.com/wieluk/psychopy_linux_installer/releases)
[![GitHub Actions Workflow Status](https://img.shields.io/github/actions/workflow/status/wieluk/psychopy_linux_installer/scheduled_workflow.yaml?branch=main)](https://github.com/wieluk/psychopy_linux_installer/actions)
![GitHub file size in bytes](https://img.shields.io/github/size/wieluk/psychopy_linux_installer/psychopy_linux_installer?branch=main&label=installer%20size)
[![GitHub Downloads (specific asset, all releases)](https://img.shields.io/github/downloads/wieluk/psychopy_linux_installer/latest/psychopy_linux_installer?label=Latest%20Release%20Downloads
)](https://tooomm.github.io/github-release-stats/?username=wieluk&repository=psychopy_linux_installer)

---

This script installs [PsychoPy](https://www.psychopy.org/) on most Linux distributions. It installs the system libraries, Python, wxPython and PsychoPy into their own folder and adds a desktop shortcut, a terminal command and an uninstaller.

**Recommended: [PsychoPy Studio](https://psychopy.org/about/psychopystudio.html), PsychoPy's new app.** It brings its own Python and needs no wxPython, so there are no long builds or dependency issues:

```bash
bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer) --studio
```

Compared to downloading the AppImage yourself, this also installs the system libraries it needs (e.g. `libfuse2`), adds a desktop shortcut and a terminal command, and includes an uninstaller.

## Table of Contents

1. [Supported Distributions](#supported-distributions)
2. [Usage](#usage)
3. [Options](#options)
4. [Examples](#examples)
5. [After Installation](#after-installation)
6. [Uninstalling PsychoPy](#uninstalling-psychopy)
7. [Troubleshooting](#troubleshooting)
8. [Contributing & Support](#contributing--support)
9. [Prebuilt wxPython Wheels](#prebuilt-wxpython-wheels)

## Supported Distributions

Tested on:

- **Ubuntu:** 26.04, 24.04, 22.04 (and Ubuntu-based distributions such as Linux Mint and Pop!_OS)
- **Debian:** 13, 12
- **Fedora:** 45, 44
- **AlmaLinux / Rocky Linux:** 10, 9 (also RHEL and CentOS Stream)
- **openSUSE Leap:** 16
- **Arch Linux:** rolling (and Arch-based distributions such as Manjaro)

Other distributions with apt, dnf, yum, pacman or zypper usually work as well.

## Usage

Install `curl` with your package manager if it is not already installed, then run one of:

```bash
# In a window; without a graphical display, in the terminal with the default options
bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer)

# Command line, with any of the options below
bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer) --install-dir=/opt/psychopy

# PsychoPy Studio
bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer) --studio
```

Started without options, the installer opens its window. It shows every option on one page with the matching command line, which you can copy to repeat the installation without the window. After Install it shows the steps, the progress and the log, asks its questions there, including the sudo password, and ends with the result. It needs no extra packages: the installer downloads the window program of its release into its temporary folder, checks its sha256 checksum and deletes it afterwards. Where no window can open (no graphical display, an architecture other than x86_64 or aarch64, no download), the installer says why and installs with the default options in the terminal; `--gui` makes the window required instead.

To keep the installer for later use:

```bash
curl -LOsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer
chmod +x psychopy_linux_installer
./psychopy_linux_installer [options]
```

## Options

| Option | Description | Default |
|--------|-------------|---------|
| `--psychopy-version=VERSION` | PsychoPy version, e.g. `2024.2.4`, `latest` or `git`. | `latest` |
| `--psychopy-app-version=VERSION` | Version of the classic GUI package `psychopy_app`, used from PsychoPy `2026.2.0` on. | `latest` |
| `--python-version=[3.8\|3.9\|3.10\|3.11]` | Python version; a patch version such as `3.10.12` also works. Python 3.11 needs PsychoPy `2025.2.0` or newer. | `3.10` |
| `--wxpython-version=VERSION` | wxPython version. Python 3.8/3.9 default to `4.2.1`. | `4.3.2` |
| `--build-wxpython` | Build wxPython from source even if a prebuilt wheel exists. | *false* |
| `--wxpython-wheel-index=URL` | Another place to look for wxPython wheels: a URL such as `https://extras.wxpython.org/wxPython4/extras/linux/gtk3/ubuntu-24.04/`, or a local folder. | *(none)* |
| `--install-dir=DIR` | Installation directory. | `/opt/psychopy` |
| `--target-users=USER1,USER2,...\|*` | Users to create shortcuts and the command for, or `*` for all users. | *current user* |
| `--venv-name=NAME` | Name of the installation folder and of the command. | `PsychoPy-${PSYCHOPY_VERSION}-Python${PYTHON_VERSION}` |
| `--additional-packages=PKG,PKG,…` | Extra pip packages, e.g. `psychopy_bids,psychopy-crs==0.0.2`. | *(none)* |
| `--requirements-file=FILE` | Install the pip packages of a requirements file. | *(none)* |
| `--sudo-mode=[ask\|auto\|error\|continue\|force]` | When to use `sudo`: ask each time, use it automatically, stop, skip the command, or always. | `ask` |
| `--non-interactive` | Run without prompts; implies `--sudo-mode=auto`. | *false* |
| `--desktop-shortcuts=LIST\|all\|none` | Shortcuts to create: `psychopy`, `builder`, `coder`. | `psychopy` |
| `--disable-path` | Don't add the command to PATH. | *false* |
| `--remove-psychopy-settings` | Delete the PsychoPy settings in `~/.psychopy3`. | *false* |
| `--no-fonts` | Don't install font packages. | *false* |
| `--cleanup` | Remove build packages and caches afterwards. Later installs without admin rights may then fail. | *false* |
| `--studio` | Install PsychoPy Studio (an AppImage) instead of the classic app. | *false* |
| `--studio-version=VERSION` | PsychoPy Studio version, with `--studio`. | `latest` |
| `--remove-studio-settings` | Delete the PsychoPy Studio settings in `~/.config/psychopy4`, with `--studio`. | *false* |
| `--gui` | Require the window, which opens by default without options; fails instead of falling back to the terminal. Takes no other options. | *false* |
| `-f`, `--force-overwrite` | Replace an existing installation folder. | *false* |
| `--log-level=[debug\|info\|warning\|error]` | Terminal output; `debug` shows every command's output. | `info` |
| `--version` | Print the installer version. | |
| `-h`, `--help` | Show the help. | |

**Notes:**

- Run the installer as your normal user; it asks for `sudo` itself where needed.
- Without admin rights, `--sudo-mode=continue --install-dir=~/psychopy` works once an administrator has installed PsychoPy on the system before.
- From PsychoPy `2026.1.0` on, the installer asks whether to install the classic app or PsychoPy Studio; `--non-interactive` installs the classic app.

## Examples

```bash
./psychopy_linux_installer --psychopy-version=2024.2.4 --python-version=3.10 --install-dir=/home/ubuntu/psychopy --venv-name=custom-psychopy --additional-packages=psychopy_bids,seedir,psychopy-crs==0.0.2 --sudo-mode=auto
```

## After Installation

Start PsychoPy from the desktop shortcut, or with the command named like the installation folder, e.g. `PsychoPy-2026.2.5-Python3.10`. The installer prints the command and the installation path at the end; `<installation folder>/start_psychopy` works as well.

The log file is in the installation folder.

## Uninstalling PsychoPy

```bash
/opt/psychopy/PsychoPy-${PSYCHOPY_VERSION}-Python${PYTHON_VERSION}/start_psychopy --uninstall
```

or, if the command is in your PATH, `${VENV_NAME} --uninstall`.

This removes the installation with its shortcuts and command, and asks before removing what installations share: the system packages the installer added, `uv` and its Python, the `psychopy` group, the limits file and the user settings. These stay while other PsychoPy installations in the same directory still use them.

## Troubleshooting

- Make sure your package manager works and isn't locked by another process.
- If the prebuilt wxPython doesn't work, retry with `--build-wxpython`. Building takes 30 minutes or more and needs about 4 GB free in `/tmp`.
- On RHEL, Rocky or Alma Linux, enable EPEL (`sudo dnf install epel-release && sudo crb enable`) and re-run the installer: some packages, and from version 10 on WebKitGTK, are only there.
- If the window can't open (e.g. over SSH without X forwarding), the installer says why, and installs with the default options in the terminal (with `--gui`, it stops instead). `PSYCHOPY_INSTALLER_GUI=/path/to/psychopy_linux_installer_gui` uses a GUI you built from `gui/` with `cargo build --release`.
- Check the log file; its path is shown in the terminal.
- Search the [existing issues](https://github.com/wieluk/psychopy_linux_installer/issues?q=is%3Aissue) before opening a new one.

## Contributing & Support

- Contributions, bug reports and feature requests are welcome. Please fork the repository and open a pull request.
- For help or to report issues, use the [issue tracker](https://github.com/wieluk/psychopy_linux_installer/issues) and attach the log file.
- For general PsychoPy questions, visit the [PsychoPy forum](https://discourse.psychopy.org/).

## Prebuilt wxPython Wheels

There is a prebuilt wxPython wheel for Python 3.10 (the default) on Ubuntu 26.04, 24.04 and 22.04, Debian 13 and 12, Fedora 45 and 44, openSUSE Leap 16, AlmaLinux/Rocky 10 and 9 (10 needs EPEL), and Arch. Distributions based on one of these use its wheel. Every other combination builds wxPython from source during the installation.

The wheels don't depend on the installer version. A weekly check installs each one on the current release of its system and builds it again if it no longer works, for example after a library update on Arch.

Each system has a page listing its wheels, e.g. [`wheels/ubuntu24/`](https://wieluk.github.io/psychopy_linux_installer/wheels/ubuntu24/); the [overview](https://wieluk.github.io/psychopy_linux_installer/) lists all systems. They work without the installer too: `uv pip install --find-links <page> wxpython`.

---
