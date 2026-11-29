#!/usr/bin/env bash
############################################################################
#
# Install the PX4 build environment from Tools/setup/vendor without using
# the network.
#
#   bash Tools/setup/offline_install.sh            # install everything local
#   bash Tools/setup/offline_install.sh --check    # report only, no changes
#
# What it installs:
#   * Xtensa ESP32 compiler  -> <prefix>/xtensa-esp-elf (default /opt)
#   * Python packages        -> from vendored wheels, `pip --no-index`
#   * optionally .deb files  -> Tools/setup/vendor/apt-debs (--apt-debs)
#
# What it does NOT install: distribution packages (build-essential, cmake,
# gcc-arm-none-eabi, gz-harmonic, ...). Those are machine/OS specific; the
# exact list is in Tools/setup/apt-*.txt and `--check` reports what is
# missing on this machine. See Tools/setup/OFFLINE.md.
#
# No network access is attempted. If a required asset is missing the script
# fails and says which file to fetch with Tools/setup/fetch_vendor.sh.
#
############################################################################

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
VENDOR_DIR="${SCRIPT_DIR}/vendor"
WHEELS_DIR="${VENDOR_DIR}/wheels"

XTENSA_NAME="xtensa-esp-elf-13.2.0_20240530-x86_64-linux-gnu"
XTENSA_SHA256="fcef03d87eac44c0dbee2bbee98443ed2fcf82720dcd8ebfe00640807b0f07c2"
XTENSA_PARTS="${VENDOR_DIR}/toolchains/${XTENSA_NAME}.tar.xz.part-*"

PREFIX="/opt"
DO_TOOLCHAIN="true"
DO_PYTHON="true"
DO_CHECK="false"
DO_CHECKSUM="true"
DO_HARDWARE="false"
APT_DEB_DIR=""
PIP_EXTRAS=()

usage() {
	cat <<EOF
Usage: $(basename "$0") [options]

Install PX4 build dependencies from Tools/setup/vendor, offline.

Options:
  --check             Report what is installed/missing, change nothing.
  --prefix DIR        Install the Xtensa toolchain under DIR
                      (default: /opt, or \$HOME/.local/px4-toolchains when
                      /opt is not writable and sudo is unavailable).
  --no-toolchain      Skip the Xtensa toolchain.
  --no-python         Skip the Python packages.
  --requirements FILE Add a pip requirements file (repeatable). Default:
                      requirements.txt + optional-requirements.txt.
  --apt-debs [DIR]    Install all .deb files in DIR (default
                      Tools/setup/vendor/apt-debs) with apt, no downloads.
  --hardware          Install the udev rules for flight-controller USB access
                      (Tools/setup/99-px4.rules) and add the current user to
                      the dialout group, so flashing a real board works
                      without sudo. Needs sudo; re-login after.
  --no-checksum       Skip sha256 verification of vendored files.
  -h, --help          Show this help.

Afterwards, open a new shell (or re-source ~/.bashrc) so that
${PREFIX}/xtensa-esp-elf/bin is on PATH, and see OFFLINE.md for the
per-machine packages that still have to come from the distribution.
EOF
}

log() { printf '\033[1;34m[offline]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[offline] WARNING:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31m[offline] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
	case "$1" in
		--check) DO_CHECK="true" ;;
		--prefix) PREFIX="${2:?--prefix needs a directory}"; shift ;;
		--no-toolchain) DO_TOOLCHAIN="false" ;;
		--no-python) DO_PYTHON="false" ;;
		--requirements) PIP_EXTRAS+=("${2:?--requirements needs a file}"); shift ;;
		--apt-debs)
			APT_DEB_DIR="${VENDOR_DIR}/apt-debs"
			if [[ $# -gt 1 && "$2" != --* ]]; then APT_DEB_DIR="$2"; shift; fi
			;;
		--hardware) DO_HARDWARE="true" ;;
		--no-checksum) DO_CHECKSUM="false" ;;
		-h|--help) usage; exit 0 ;;
		*) die "unknown option: $1 (try --help)" ;;
	esac
	shift
done

SUDO=""
if [[ "$(id -u)" -ne 0 ]]; then
	SUDO="sudo"
fi

if [[ "$DO_CHECK" == "false" && "$PREFIX" == "/opt" && "$(id -u)" -ne 0 ]] && ! command -v sudo > /dev/null 2>&1; then
	PREFIX="${HOME}/.local/px4-toolchains"
	warn "no sudo available, installing the Xtensa toolchain into ${PREFIX}"
fi

print_machine_list() {
	local missing=0 f p
	printf '\nDistribution packages (Tools/setup/apt-*.txt):\n'
	for f in general nuttx sim gazebo; do
		[[ -f "${SCRIPT_DIR}/apt-${f}.txt" ]] || continue
		local miss=()
		while read -r p; do
			[[ -z "$p" || "$p" == \#* ]] && continue
			if command -v dpkg-query > /dev/null 2>&1 &&
				[[ "$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null || true)" == *"install ok installed"* ]]; then
				continue
			fi
			miss+=("$p")
		done < "${SCRIPT_DIR}/apt-${f}.txt"
		if [[ ${#miss[@]} -eq 0 ]]; then
			printf '  \033[1;32mok\033[0m       apt-%s.txt\n' "$f"
		else
			printf '  \033[1;31mMISSING\033[0m  apt-%s.txt: %s\n' "$f" "${miss[*]}"
			missing=1
		fi
	done
	return $missing
}

check_xtensa() {
	local dir="$1"
	[[ -x "${dir}/xtensa-esp-elf/bin/xtensa-esp-elf-gcc" ]]
}

do_check() {
	local rc=0
	printf '\nHost: %s %s, %s\n' "$(uname -s)" "$(uname -m)" "$(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}")"
	printf 'Python: %s\n' "$(python3 --version 2>&1 || echo 'not found')"

	printf '\nVendored assets (%s):\n' "$VENDOR_DIR"
	if compgen -G "$XTENSA_PARTS" > /dev/null; then
		printf '  \033[1;32mok\033[0m       Xtensa toolchain (%s parts)\n' "$(ls $XTENSA_PARTS | wc -l)"
	elif check_xtensa "$PREFIX"; then
		printf '  \033[1;33mn/a\033[0m      Xtensa toolchain already installed in %s\n' "$PREFIX"
	else
		printf '  \033[1;31mMISSING\033[0m  Xtensa toolchain (run fetch_vendor.sh, or a --no-toolchain install)\n'
		rc=1
	fi
	if compgen -G "${WHEELS_DIR}/*.whl" > /dev/null; then
		printf '  \033[1;32mok\033[0m       Python wheels (%s files, %s)\n' \
			"$(ls "${WHEELS_DIR}"/*.whl | wc -l)" "$(du -sh "$WHEELS_DIR" | cut -f1)"
	else
		printf '  \033[1;31mMISSING\033[0m  Python wheels in %s\n' "$WHEELS_DIR"
		rc=1
	fi

	if compgen -G "${WHEELS_DIR}/*.whl" > /dev/null; then
		check_python_wheels || rc=1
	fi

	printf '\nToolchain on PATH:\n'
	if command -v xtensa-esp-elf-gcc > /dev/null 2>&1; then
		printf '  \033[1;32mok\033[0m       %s\n' "$(command -v xtensa-esp-elf-gcc)"
	elif check_xtensa "$PREFIX"; then
		printf '  \033[1;31mMISSING\033[0m  installed in %s but not on PATH (re-source ~/.bashrc)\n' "$PREFIX"
		rc=1
	else
		printf '  \033[1;31mMISSING\033[0m  xtensa-esp-elf-gcc\n'
		rc=1
	fi

	check_hardware_access || rc=1
	print_machine_list || rc=1
	report_optional_packages

	printf '\n'
	if [[ $rc -eq 0 ]]; then
		printf 'Everything needed for an offline build is present.\n'
	else
		printf 'Some prerequisites are missing, see above (and Tools/setup/OFFLINE.md).\n'
	fi
	return $rc
}

verify_manifest() {
	local manifest="${VENDOR_DIR}/MANIFEST.sha256"
	[[ -f "$manifest" ]] || { warn "no MANIFEST.sha256, skipping checksum verification"; return 0; }
	log "verifying vendored files (sha256)"
	( cd "$VENDOR_DIR" && sha256sum --quiet -c MANIFEST.sha256 ) ||
		die "vendored files do not match MANIFEST.sha256 (corrupt or partially committed?)"
}

install_xtensa() {
	local bin="${PREFIX}/xtensa-esp-elf/bin/xtensa-esp-elf-gcc"

	if check_xtensa "$PREFIX"; then
		log "Xtensa toolchain already installed in ${PREFIX}/xtensa-esp-elf"
	elif check_xtensa /opt; then
		log "Xtensa toolchain already installed in /opt/xtensa-esp-elf"
		PREFIX="/opt"
	elif command -v xtensa-esp-elf-gcc > /dev/null 2>&1; then
		log "Xtensa toolchain already on PATH: $(command -v xtensa-esp-elf-gcc)"
		return 0
	else
		compgen -G "$XTENSA_PARTS" > /dev/null ||
			die "missing ${XTENSA_NAME}.tar.xz.part-* in ${VENDOR_DIR}/toolchains (see Tools/setup/OFFLINE.md)"

		local tmp
		tmp=$(mktemp -d)
		log "assembling ${XTENSA_NAME}.tar.xz"
		cat $XTENSA_PARTS > "${tmp}/${XTENSA_NAME}.tar.xz"

		if [[ "$DO_CHECKSUM" == "true" ]]; then
			echo "${XTENSA_SHA256}  ${tmp}/${XTENSA_NAME}.tar.xz" | sha256sum --quiet -c - ||
				die "Xtensa archive checksum mismatch"
		fi

		command -v tar > /dev/null 2>&1 || die "tar is required"
		log "extracting into ${PREFIX} (this takes a minute)"
		$SUDO mkdir -p "$PREFIX"
		$SUDO tar -xJf "${tmp}/${XTENSA_NAME}.tar.xz" -C "$PREFIX"
		$SUDO chmod -R a+rX "${PREFIX}/xtensa-esp-elf"
		rm -rf "$tmp"
		[[ -x "$bin" ]] || die "extraction did not produce $bin"
	fi

	local env_line="export PATH=\$PATH:${PREFIX}/xtensa-esp-elf/bin"
	if ! grep -qxF "$env_line" "${HOME}/.bashrc" 2>/dev/null; then
		log "adding the toolchain to PATH in ${HOME}/.bashrc"
		printf '\n# PX4 Xtensa (ESP32) toolchain\n%s\n' "$env_line" >> "${HOME}/.bashrc"
	fi
}

# pip arguments shared by the installer and the checker
pip_install_args() {
	PIP_ARGS=(--no-index --find-links "$WHEELS_DIR" --disable-pip-version-check)
	local stdlib
	stdlib=$(python3 -c 'import sysconfig; print(sysconfig.get_path("stdlib"))' 2>/dev/null || true)
	if [[ -n "${VIRTUAL_ENV:-}" ]]; then
		:
	elif [[ -n "$stdlib" && -f "${stdlib}/EXTERNALLY-MANAGED" ]]; then
		PIP_ARGS+=(--break-system-packages)
	else
		PIP_ARGS+=(--user)
	fi
}

# Can the vendored wheels satisfy requirements.txt for this interpreter?
check_python_wheels() {
	local fail=0
	if ! python3 -m pip install --help 2>/dev/null | grep -q -- "--dry-run"; then
		printf '  \033[1;33mskip\033[0m     pip too old for --dry-run, cannot check python %s\n' "$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
		return 0
	fi
	pip_install_args
	if python3 -m pip install --dry-run --ignore-installed --quiet "${PIP_ARGS[@]}" \
			-r "${SCRIPT_DIR}/requirements.txt" > /dev/null 2>&1; then
		printf '  \033[1;32mok\033[0m       python %s packages resolve from the vendored wheels\n' \
			"$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
	else
		printf '  \033[1;31mMISSING\033[0m  no complete wheel set for python %s; run\n' \
			"$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
		printf '            Tools/setup/fetch_vendor.sh --pythons "%s" (with network), then commit the result\n' \
			"$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])')"
		fail=1
	fi
	return $fail
}

install_python() {
	local py=python3
	command -v $py > /dev/null 2>&1 || die "python3 is required"
	compgen -G "${WHEELS_DIR}/*.whl" > /dev/null ||
		die "no wheels in ${WHEELS_DIR} (see Tools/setup/OFFLINE.md)"

	local reqs=("${SCRIPT_DIR}/requirements.txt" "${SCRIPT_DIR}/optional-requirements.txt")
	if [[ ${#PIP_EXTRAS[@]} -gt 0 ]]; then
		reqs=("${PIP_EXTRAS[@]}")
	fi

	local req_args=()
	local r
	for r in "${reqs[@]}"; do req_args+=(-r "$r"); done
	pip_install_args

	log "installing Python packages from ${WHEELS_DIR} (offline)"
	$py -m pip install "${PIP_ARGS[@]}" "${req_args[@]}"
	log "Python packages installed"
}

# USB access for flashing real flight controllers
UDER_RULES_FILE="/etc/udev/rules.d/99-px4-dev.rules"

in_dialout() {
	id -nG "${USER:-$(id -un)}" 2>/dev/null | tr ' ' '\n' | grep -qx dialout
}

# Optional packages: reported, never fatal.
report_optional_packages() {
	local f="${SCRIPT_DIR}/apt-hardware.txt" p miss=()
	[[ -f "$f" ]] || return 0
	while read -r p; do
		[[ -z "$p" || "$p" == \#* ]] && continue
		if command -v dpkg-query > /dev/null 2>&1 &&
			[[ "$(dpkg-query -W -f='${Status}' "$p" 2>/dev/null || true)" == *"install ok installed"* ]]; then
			continue
		fi
		miss+=("$p")
	done < "$f"
	if [[ ${#miss[@]} -gt 0 ]]; then
		printf '  \033[1;33moptional\033[0m %s (only for board recovery / extras)\n' "${miss[*]}"
	fi
}

check_hardware_access() {
	local fail=0
	printf '\nFlight-controller USB access:\n'
	if [[ -f "$UDER_RULES_FILE" ]]; then
		printf '  \033[1;32mok\033[0m       %s\n' "$UDER_RULES_FILE"
	else
		printf '  \033[1;33mwarn\033[0m     no udev rules (%s missing; run --hardware, or flash as root)\n' "$UDER_RULES_FILE"
	fi
	if in_dialout; then
		printf '  \033[1;32mok\033[0m       %s is in the dialout group\n' "${USER:-$(id -un)}"
	else
		printf '  \033[1;33mwarn\033[0m     %s is not in dialout (run --hardware, then re-login)\n' "${USER:-$(id -un)}"
	fi
	return $fail
}

install_hardware() {
	local rules_src="${SCRIPT_DIR}/99-px4.rules"
	if [[ -f "$rules_src" ]]; then
		if [[ -f "$UDER_RULES_FILE" ]] && cmp -s "$rules_src" "$UDER_RULES_FILE"; then
			log "udev rules already installed in ${UDER_RULES_FILE}"
		else
			log "installing udev rules into ${UDER_RULES_FILE}"
			$SUDO install -m 0644 "$rules_src" "$UDER_RULES_FILE"
			if command -v udevadm > /dev/null 2>&1; then
				$SUDO udevadm control --reload-rules || warn "udevadm reload failed"
				$SUDO udevadm trigger || warn "udevadm trigger failed"
			fi
		fi
	else
		warn "Tools/setup/99-px4.rules not found, skipping udev rules"
	fi

	if in_dialout; then
		log "${USER:-$(id -un)} is already in the dialout group"
	else
		log "adding ${USER:-$(id -un)} to the dialout group (log out and back in to apply)"
		$SUDO usermod -aG dialout "${USER:-$(id -un)}" || warn "could not add user to dialout"
	fi
}

install_apt_debs() {
	local dir="$APT_DEB_DIR"
	compgen -G "${dir}/*.deb" > /dev/null || die "no .deb files in ${dir}"
	log "installing $(ls "${dir}"/*.deb | wc -l) packages from ${dir} (no downloads)"
	$SUDO apt-get -y --no-download install "${dir}"/*.deb
}

if [[ "$DO_CHECK" == "true" ]]; then
	do_check
	exit $?
fi

if [[ "$DO_CHECKSUM" == "true" ]]; then verify_manifest; fi
if [[ "$DO_TOOLCHAIN" == "true" ]]; then install_xtensa; fi
if [[ "$DO_PYTHON" == "true" ]]; then install_python; fi
if [[ -n "$APT_DEB_DIR" ]]; then install_apt_debs; fi
if [[ "$DO_HARDWARE" == "true" ]]; then install_hardware; fi

log "done"
do_check || true
