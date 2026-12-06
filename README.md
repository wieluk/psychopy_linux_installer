# PsychoPy Installation Script for Linux

[![GitHub Release](https://img.shields.io/github/v/release/wieluk/psychopy_linux_installer)](https://github.com/wieluk/psychopy_linux_installer/releases)
[![GitHub Actions Workflow Status](https://img.shields.io/github/actions/workflow/status/wieluk/psychopy_linux_installer/scheduled_workflow.yaml?branch=main)](https://github.com/wieluk/psychopy_linux_installer/actions)
![GitHub file size in bytes](https://img.shields.io/github/size/wieluk/psychopy_linux_installer/psychopy_linux_installer?branch=main&label=installer%20size)
[![GitHub Downloads (specific asset, all releases)](https://img.shields.io/github/downloads/wieluk/psychopy_linux_installer/latest/psychopy_linux_installer?label=Latest%20Release%20Downloads
)](https://tooomm.github.io/github-release-stats/?username=wieluk&repository=psychopy_linux_installer)

---

This script automates the installation of [PsychoPy](https://www.psychopy.org/) on a wide range of Linux distributions, handling all dependencies and environment setup for you.

**Recommended: [PsychoPy Studio](https://psychopy.org/about/psychopystudio.html), PsychoPy's new app.** It sets up Python and PsychoPy on its own and drops wxPython entirely, so there are no long wxPython builds or dependency issues:

```bash
bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer) --studio
```

Compared to downloading the AppImage yourself, this also installs the system libraries it needs (e.g. `libfuse2`), adds a desktop shortcut and a terminal command, falls back to running without FUSE if mounting fails, and includes an uninstaller.

## Table of Contents

1. [Supported and Tested Distributions](#supported-and-tested-distributions)
2. [Usage](#usage)
3. [Options](#options)
4. [Examples](#examples)
5. [How the Installer Works](#how-the-installer-works)
6. [Post-Installation](#post-installation)
7. [Uninstalling PsychoPy](#uninstalling-psychopy)ä
8. [Uninstalling PsychoPy](#uninstalling-psychopy)
10. [Troubleshooting](#troubleshooting)
11. [Contributing & Support](#contributing--support)

## Supported and Tested Distributions

The installer has been tested and confirmed to work on the following Linux distributions:

- **Ubuntu:** 26.04, 24.04, 22.04
- **Pop!_OS:** 22.04
- **Debian:** 13, 12
- **Fedora:** 45, 44
- **AlmaLinux / Rocky Linux:** 10, 9 (RHEL and CentOS Stream use the same wheels)
- **Linux Mint:** 22
- **openSUSE Leap:** 16
- **Arch Linux:** rolling (Arch-based distributions such as Manjaro use its wheels)

While these distributions are tested, the script is designed to be compatible with other Linux distributions as well.

## Usage

Install `curl` with your package manager if it is not already installed.

### Option 1: One-line Install

Run the installer directly without saving it to disk:

- **GUI Mode** (requires `curl` and `zenity`):

  ```bash
  bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer) --gui
  ```

- **Command-Line Mode**:

  ```bash
  bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer)
  ```

- **PsychoPy Studio Mode** (lightweight: no Python/wxPython, just an AppImage):

  ```bash
  bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer) --studio
  ```

### Option 2: Download Script for Reuse

1. **Download the installer script:**

   ```bash
   curl -LOsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer
   ```

2. **Make it executable:**

   ```bash
   chmod +x psychopy_linux_installer
   ```

3. **Run the installer:**

   - **GUI Mode** (requires `curl` and `zenity`):

     ```bash
     ./psychopy_linux_installer --gui
     ```

   - **Command-Line Mode**:

     ```bash
     ./psychopy_linux_installer
     ```

   - **PsychoPy Studio Mode**:

     ```bash
     ./psychopy_linux_installer --studio
     ```

## Options

| Option | Description | Default |
|--------|-------------|---------|
| `--psychopy-version=VERSION` | Specify the PsychoPy version to install (e.g. `2024.2.4`, `latest`, or `git`). | `latest` |
| `--psychopy-app-version=VERSION` | Specify the PsychoPy App (classic GUI) version. Only used from PsychoPy `2026.2.0` onward, where the GUI lives in the separate `psychopy_app` package. Versioned independently from `--psychopy-version` since `psychopy-app` releases lag behind `psychopy` on PyPI. | `latest` |
| `--python-version=[3.8.x\|3.9.x\|3.10.x\|3.11.x]` | Choose the Python version for the PsychoPy environment. Patch version is optional.<br>Python 3.11 needs PsychoPy `2025.2.0` or newer; the installer checks each PsychoPy version's supported range on PyPI before installing. | `3.10` |
| `--wxpython-version=VERSION` | Specify the wxPython version to install (e.g. `4.3.2`).<br>Python 3.8/3.9 installs default to `4.2.1`, the newest version with prebuilt wheels for them. | `4.3.2` |
| `--build-wxpython` | Force building wxPython from source instead of downloading prebuilt wheels,<br>even if wheels are available. | *false* |
| `--wxpython-wheel-index=URL` | Provide a custom URL for wxPython wheels. Useful for rolling distributions (e.g., Arch) <br> or distributions that can use wheels built for another compatible system (e.g., Ubuntu-based).<br>Example:<br> `--wxpython-wheel-index=`<br>`https://extras.wxpython.org/wxPython4/extras/linux/gtk3/ubuntu-24.04/`<br>A local folder containing the wheel also works, as an absolute path or `file://` URL. | *(none)* |
| `--install-dir=DIR` | Set the installation directory for PsychoPy. | `/opt/psychopy` |
| `--target-users=USER1,USER2,...\|*` | Comma-separated users to install for, or '*' for all real users.<br>Adds users to psychopy group and creates symlink/shortcuts | *current user* (the user who ran `sudo` when run through `sudo`) |
| `--venv-name=NAME` | Set a custom name for the virtual environment folder. | `PsychoPy-${PSYCHOPY_VERSION}-Python${PYTHON_VERSION}` |
| `--additional-packages=PKG,PKG,…` | List extra pip packages to install (comma-separated, supports `package==version`).<br>Example:<br>`--additional-packages=psychopy_bids,seedir,psychopy-crs==0.0.2` | *(none)* |
| `--requirements-file=FILE` | Install all pip packages listed in the given requirements file into the PsychoPy environment. | (none) |
| `--sudo-mode=[ask\|auto\|error\|continue\|force]` | Control how `sudo` is used for system commands:<br>**ask**: Prompt each time sudo is needed.<br>**auto**: Use sudo automatically when required.<br>**error**: Exit if sudo is needed.<br>**continue**: Skip commands needing sudo.<br>**force**: Always use sudo, even if not strictly necessary. | `ask` |
| `--non-interactive` | Run unattended; sets `--sudo-mode=auto` unless specified. | *false* |
| `--desktop-shortcuts=LIST\|all\|none` | Shortcuts to create. Comma-separated list of: `psychopy`, `builder`, `coder`.<br>Use `all` for all three, `none` for no shortcuts. | `psychopy` |
| `--disable-path` | Do not create a symlink in `/usr/local/bin` or `~/.local/bin`. | *false* |
| `--remove-psychopy-settings` | Delete existing PsychoPy user settings at `~/.psychopy3` during installation. | *false* |
| `--no-fonts` | Skip installation of additional font packages. | *false* |
| `--cleanup` | Removes build packages, uv cache and locally built wxPython wheels after installation.<br>**Warning**: Setting this may cause non-admin installations to fail after this main installation. | *false* |
| `--studio` | Install [PsychoPy Studio](https://github.com/psychopy/psychopy-studio) (a self-contained AppImage) instead of the classic Python/wxPython app.<br>No Python, venv, or wxPython is installed; Studio manages its own Python environment internally.<br>Offered as an option when `--psychopy-version` resolves to `2026.1.0` or later (see Notes below); the classic app remains the default even then.<br>Cannot be combined with `--psychopy-version`, `--psychopy-app-version`, `--python-version`, `--wxpython-version`, `--build-wxpython`, `--wxpython-wheel-index`, `--additional-packages`, `--requirements-file`, `--no-fonts`, or `--remove-psychopy-settings`. Passing any of these together with `--studio` is an error. | *false* |
| `--studio-version=VERSION` | Specify the PsychoPy Studio version to install (e.g. `2026.1.2`, or `latest`). Only valid together with `--studio`. | `latest` |
| `--remove-studio-settings` | Delete existing PsychoPy Studio settings at `~/.config/psychopy4` during installation. Only valid together with `--studio`. | *false* |
| `--gui` | Launch the graphical installer (ignores other command-line options). | *false* |
| `-f`, `--force-overwrite` | Overwrite the target install folder if it already exists. | *false* |
| `--log-level=LEVEL` | Set the log level. Valid values: `debug`, `info`, `warning`, `error`.<br>`debug` shows full command output. | `info` |
| `--version` | Print the installer script version and exit. | *(n/a)* |
| `-h`, `--help` | Show usage information and exit. | *(n/a)* |

**Note:**

- Running with sudo: run the installer as your normal user; it asks for `sudo` only for the steps that need it. Run through `sudo`, it installs for the user who ran `sudo` instead of root, but the installation then belongs to root.
- Non-Admin Installation: The `--sudo-mode=continue --install-dir=~/psychopy` option enables non-admin users to upgrade or reinstall if the packages are already installed. This option assumes an administrator has previously run the installation.
- Version Selection: The `--psychopy-version` and `--wxpython-version` options accept specific versions from [PyPI](https://pypi.org), as well as `latest` or `git`. Note that `git` versions may be unstable and are generally not recommended.
- If requirements.txt contains relative paths to wheel files, the wheels folder must be in the same directory as requirements.txt.
- PsychoPy Studio: [PsychoPy Studio](https://github.com/psychopy/psychopy-studio) (an Electron-based replacement for the classic app) is available from PsychoPy `2026.1.0` onward, versioned independently via `--studio-version` (default `latest`). It is unrelated to `--psychopy-version`, which classic-app installs use instead. Starting with PsychoPy `2026.2.0`, the classic desktop app's GUI code additionally moved to a separate `psychopy_app` package. The classic app remains the default install for any version. If `--psychopy-version` resolves to `2026.1.0` or later and `--studio` wasn't passed, interactive installs are offered a choice between the two (choosing Studio installs the Studio release of that same version); `--non-interactive` installs default to the classic app. Pass `--studio` explicitly to install PsychoPy Studio instead.

## Examples

```bash
bash <(curl -LsSf https://github.com/wieluk/psychopy_linux_installer/releases/latest/download/psychopy_linux_installer) --psychopy-version=2024.2.4 --python-version=3.10 --install-dir=/home/ubuntu/psychopy --venv-name=custom-psychopy --additional-packages=psychopy_bids,seedir,psychopy-crs==0.0.2 --sudo-mode=auto
```

```bash
./psychopy_linux_installer --psychopy-version=2024.2.4 --python-version=3.10 --install-dir=/home/ubuntu/psychopy --venv-name=custom-psychopy --additional-packages=psychopy_bids,seedir,psychopy-crs==0.0.2 --sudo-mode=auto
```

## How the Installer Works

- Detects your Linux distribution and package manager (supports apt, yum, dnf, pacman, and zypper).
- Installs the runtime libraries PsychoPy needs. Compilers and headers are only installed when a package has no prebuilt wheel for your system and must be built from source.
- Installs a pinned version of [uv](https://docs.astral.sh/uv/) (a fast Python package manager) and uses it to install the specified Python version (3.8 to 3.11). The environment always uses the Python that uv installs, never the system's Python, so distribution updates can't change it.
- Sets up the PsychoPy installation directory at `${INSTALL_DIR}/PsychoPy-${PSYCHOPY_VERSION}-Python${PYTHON_VERSION}` (default: `/opt/psychopy`). You can customize this with `--install-dir` and `--venv-name`.
- Creates a virtual environment and installs wxPython (downloads prebuilt wheels, tries GitHub releases, or builds from source if needed). Sources without a matching wheel are noted in the log file; the terminal only warns when all of them fail.
- Upgrades pip and required Python packages, then installs the specified PsychoPy version. Compatibility limits for older PsychoPy versions (such as `numpy<2` or `pandas<2`) apply to every package install, so an extra package that needs a newer version fails with a clear message instead of breaking PsychoPy.
- Adds user to `psychopy` group and sets security limits. This happens only after all options and versions have been checked, so a mistyped option leaves the system unchanged. The limits also go to the target users' running sessions, so PsychoPy can raise its priority, and doesn't show its "Additional configuration needed" dialog, without logging out first. On openSUSE, where no login session loads `pam_limits`, the installer installs `pam-extra` and `pam-config` and enables it with `pam-config -a --limits`, so the limits also apply after the next login.
- Makes the installation readable by all users but writable only by the user who installed it. The `workspace` folder is shared: `psychopy` group members can add files there but not delete or replace each other's.
- Verifies downloaded wxPython wheels, PsychoPy Studio AppImages, uv and installer updates against the SHA-256 checksums GitHub publishes for them.
- Generates a startup wrapper script (`start_psychopy`) with uninstaller (`--uninstall`).
- Optionally creates a desktop shortcut and a symbolic link in `/usr/local/bin/` or `~/local/bin`.
- Logs all actions to a file (initially in `/tmp`, then moved to the install directory). Use `--log-level=debug` for detailed terminal output.
- `--studio` mode skips all of the above except distro/package-manager detection, the install directory, the desktop shortcut, and the PATH symlink. It downloads the [PsychoPy Studio](https://github.com/psychopy/psychopy-studio) AppImage (self-contained; it manages its own Python environment internally) plus a small set of runtime libraries (notably `libfuse2`, needed for the AppImage to self-mount) instead of installing Python, wxPython, or PsychoPy itself.

**Notes:**

- If prebuilt wxPython wheels are unavailable for your distribution, the script will attempt to build from source.
- Building wxPython from source may take significant time and require extra disk space; the installer checks free (not total) `/tmp` space and offers to increase it if it's low.

## Post-Installation

After installation, a desktop shortcut for the main PsychoPy application will be created by default. Use `--desktop-shortcuts=all` to also create Builder and Coder shortcuts, or `--desktop-shortcuts=none` to skip shortcut creation. The application will also be added to your system's PATH as:

`PsychoPy-${PSYCHOPY_VERSION}-Python${PYTHON_VERSION}` or `${VENV_NAME}`

You can also launch PsychoPy directly using the absolute path:

`${PSYCHOPY_DIR}/start_psychopy`

**Note:**
All commands, along with the installed versions and set paths, will be displayed at the end of the script.

## Uninstalling PsychoPy

To uninstall PsychoPy using the automated uninstaller, run the `start_psychopy` wrapper script with the `--uninstall` flag.

You can do this in two ways:

- **Using the absolute path (default install directory and venv name):**

  ```bash
  /opt/psychopy/PsychoPy-${PSYCHOPY_VERSION}-Python${PYTHON_VERSION}/start_psychopy --uninstall
  ```

  *(If you used a custom `--install-dir` and/or `--venv-name`, adjust the path accordingly.)*

- **If the PsychoPy wrapper is in your system PATH (symlinked as VENV_NAME):**

  ```bash
  ${VENV_NAME} --uninstall
  ```

  *(By default, `${VENV_NAME}` is `PsychoPy-${PSYCHOPY_VERSION}-Python${PYTHON_VERSION}` unless you set a custom name.)*

During uninstallation, you may be prompted to remove additional files and settings, such as:

- `/etc/security/limits.d/99-psychopylimits.conf` (on openSUSE this also disables `pam_limits` again if the installer enabled it; `pam-extra` and `pam-config` stay installed)
- the `psychopy` group
- user settings at `~/.psychopy3`
- the `uv` binary and related data
- python versions installed by `uv`
- system packages that psychopy_linux_installer added (including their dependencies)

Only packages that were not installed before are offered for removal. Packages that other software has come to depend on since are kept.

While other PsychoPy installations remain in the same install directory, none of the above is offered: they share `uv`, its Python, the group, the limits file, user settings and the system packages. Only the installation itself, its shortcuts and its command are removed. The last installation to be uninstalled takes the shared files with it. This also applies to `--non-interactive=y`.

Shortcuts and commands are only removed while they still start this installation, so a newer installation that reused the same name keeps its own.

What an installation added is recorded in `.install_manifest` next to `start_psychopy`. The uninstaller only reads this file, never runs it, and refuses to delete a directory that has no manifest.

**Note:** `--studio` installs have no Python, `uv`, or `~/.psychopy3` settings to clean up, so they skip those prompts. They are instead prompted to remove PsychoPy Studio's own settings at `~/.config/psychopy4`.

### Prebuilt wxPython wheels

Every release includes a prebuilt wxPython wheel for the default Python version (3.10) on each system below, so wxPython installs in seconds. Every other combination builds wxPython from source during the installation, which takes 30 minutes or more and needs about 4 GB free in `/tmp`. A wheel built this way is kept and reused by later installs on the same system.

Each release's wheels are listed per system at `https://wieluk.github.io/psychopy_linux_installer/wheels/<release>/<system>/`, for example [`wheels/v3.3.0/ubuntu24/`](https://wieluk.github.io/psychopy_linux_installer/wheels/v3.3.0/ubuntu24/). The links carry the wheels' SHA-256 checksums, which `uv` and `pip` check, and a page also works without the installer: `uv pip install --find-links https://wieluk.github.io/psychopy_linux_installer/wheels/v3.3.0/ubuntu24/ wxpython==4.3.2`.

| System | Python 3.10 (default) | Python 3.11 | Python 3.8 / 3.9 |
|---|---|---|---|
| Ubuntu 26.04, 24.04 | prebuilt | built from source | built from source |
| Ubuntu 22.04 | prebuilt | built from source | prebuilt (extras.wxpython.org) |
| Debian 13, 12 | prebuilt | built from source | built from source |
| Fedora 45, 44 | prebuilt | built from source | built from source |
| openSUSE Leap 16 | prebuilt | built from source | built from source |
| Rocky, AlmaLinux, RHEL, CentOS Stream 9 | prebuilt | built from source | built from source |
| Rocky, AlmaLinux, RHEL, CentOS Stream 10 | prebuilt (needs EPEL for WebKitGTK) | built from source | built from source |
| Arch Linux | prebuilt | built from source | built from source |
| Ubuntu-based (Linux Mint, Pop!_OS, Zorin) | their Ubuntu base's wheel | built from source | like their Ubuntu base |
| Arch-based (Manjaro, EndeavourOS, CachyOS) | the Arch wheel | built from source | built from source |
| Fedora-based (Nobara, Ultramarine) and Debian-based (LMDE) | the Fedora or Debian wheel of their version | built from source | built from source |
| Any other distribution | built from source | built from source | built from source |

## Troubleshooting

- Ensure your package manager is working and not locked by another process.
- If prebuilt wheels fail, use `--build-wxpython` to build from source.
- Make sure `/tmp` has enough space when building wxPython.
- On RHEL, Rocky or Alma Linux, PortAudio (needed by the `sounddevice` audio backend) and, from version 10 on, WebKitGTK (needed by the prebuilt wxPython) are only in EPEL: run `sudo dnf install epel-release && sudo crb enable` and re-run the installer.
- Review the log file (path shown in the terminal) for details on errors.
- Before opening a new issue, search [existing GitHub issues](https://github.com/wieluk/psychopy_linux_installer/issues?q=is%3Aissue) to see if your problem is already reported or resolved.

## Contributing & Support

- Contributions, bug reports, and feature requests are welcome. Please fork the repository and submit a pull request.
- For help or to report issues, use the [GitHub issue tracker](https://github.com/wieluk/psychopy_linux_installer/issues) and include the relevant log file.
- For general PsychoPy questions, visit the [PsychoPy forums](https://discourse.psychopy.org/) or the [PsychoPy GitHub repository](https://github.com/psychopy/psychopy).

---
