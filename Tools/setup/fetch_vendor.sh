#!/usr/bin/env bash
############################################################################
#
# Repopulate Tools/setup/vendor (the offline bundle) on a machine that has
# network access.
#
#   bash Tools/setup/fetch_vendor.sh                 # toolchain + wheels
#   bash Tools/setup/fetch_vendor.sh --check         # verify what is there
#   bash Tools/setup/fetch_vendor.sh --apt-debs      # also Gazebo/sim .debs
#
# The result is committed to the repository, so that everybody who clones it
# can set up the build environment with Tools/setup/offline_install.sh and
# never touch the network.
#
# Artifacts:
#   vendor/toolchains/xtensa-esp-elf-<ver>.tar.xz.part-*   Xtensa ESP32 GCC
#   vendor/wheels/*.whl                                    Python packages
#   vendor/apt-debs/*.deb                                  optional, apt-only
#   vendor/MANIFEST.sha256                                 sha256 of all of it
#
############################################################################

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
VENDOR_DIR="${SCRIPT_DIR}/vendor"
TOOLCHAIN_DIR="${VENDOR_DIR}/toolchains"
WHEELS_DIR="${VENDOR_DIR}/wheels"

XTENSA_VERSION="13.2.0_20240530"
XTENSA_NAME="xtensa-esp-elf-${XTENSA_VERSION}-x86_64-linux-gnu"
XTENSA_URL="https://github.com/espressif/crosstool-NG/releases/download/esp-${XTENSA_VERSION}/${XTENSA_NAME}.tar.xz"
XTENSA_SHA256="fcef03d87eac44c0dbee2bbee98443ed2fcf82720dcd8ebfe00640807b0f07c2"

PYTHON_VERSIONS=("3.11" "3.12")
DO_TOOLCHAIN="true"
DO_WHEELS="true"
DO_APT_DEBS="false"
DO_APT_DEBS_ALL="false"
DO_CHECK="false"
MANIFEST_ONLY="false"

log() { printf '\033[1;34m[fetch]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[fetch] WARNING:\033[0m %s\n' "$*" >&2; }
die() { printf '\033[1;31m[fetch] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
	cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --check            Verify the existing bundle, change nothing.
  --no-toolchain     Do not (re)download the Xtensa toolchain.
  --no-wheels        Do not (re)download the Python wheels.
  --pythons "3.11 3.12"
                     Python versions to fetch wheels for (default: 3.11 3.12).
  --apt-debs         Also fetch the .deb files for the Gazebo + SITL package
                     lists (apt-gazebo.txt + apt-sim.txt) into vendor/apt-debs.
  --apt-debs-all     Also fetch the .deb files for every apt-*.txt list.
  --manifest-only    Only regenerate vendor/MANIFEST.sha256 (no downloads).
  -h, --help         Show this help.
EOF
}

while [[ $# -gt 0 ]]; do
	case "$1" in
		--check) DO_CHECK="true" ;;
		--no-toolchain) DO_TOOLCHAIN="false" ;;
		--no-wheels) DO_WHEELS="false" ;;
		--pythons) read -r -a PYTHON_VERSIONS <<< "${2:?--pythons needs a list}"; shift ;;
		--apt-debs) DO_APT_DEBS="true" ;;
		--apt-debs-all) DO_APT_DEBS="true"; DO_APT_DEBS_ALL="true" ;;
		--manifest-only) MANIFEST_ONLY="true" ;;
		-h|--help) usage; exit 0 ;;
		*) die "unknown option: $1 (try --help)" ;;
	esac
	shift
done

mkdir -p "$TOOLCHAIN_DIR" "$WHEELS_DIR"

manifest() {
	( cd "$VENDOR_DIR" &&
		find . -type f \
			! -name MANIFEST.sha256 \
			! -name '*.md' \
			! -name '*.txt' \
			| LC_ALL=C sort \
			| xargs -r sha256sum ) > "${VENDOR_DIR}/MANIFEST.sha256"
	log "wrote vendor/MANIFEST.sha256 ($(wc -l < "${VENDOR_DIR}/MANIFEST.sha256") files)"
}

# Nested submodules inside the vendored trees must be materialized too,
# otherwise a build fails late in configure (e.g. the gz OpticalFlow plugin).
audit_nested_submodules() {
	local rc=0 gm d p
	while IFS= read -r gm; do
		d=$(dirname "$gm")
		while IFS= read -r p; do
			[[ -z "$p" ]] && continue
			if [[ -z "$(ls -A "${d}/${p}" 2>/dev/null)" ]]; then
				printf '\033[1;31m[fetch] nested submodule missing: %s\033[0m\n' "${d#${SCRIPT_DIR}/../}/$p" >&2
				printf '        git clone --recurse-submodules <url> %s\n' "${d}/$p" >&2
				rc=1
			fi
		done < <(git config -f "$gm" --get-regexp '^submodule\..*\.path$' 2>/dev/null | awk '{print $2}')
	done < <(find "${SCRIPT_DIR}/../.." -name .gitmodules -not -path "*/.git/*" 2>/dev/null)
	return $rc
}

check_bundle() {
	local rc=0
	local parts=("${TOOLCHAIN_DIR}/${XTENSA_NAME}.tar.xz.part-"*)
	if [[ ${#parts[@]} -gt 1 || -f "${parts[0]}" ]]; then
		local tmp
		tmp=$(mktemp)
		cat "${parts[@]}" > "$tmp"
		if echo "${XTENSA_SHA256}  ${tmp}" | sha256sum --quiet -c -; then
			log "Xtensa toolchain: ok ($(du -ch "${parts[@]}" | tail -1 | cut -f1), ${#parts[@]} parts)"
		else
			printf '\033[1;31m[fetch] Xtensa toolchain: CHECKSUM MISMATCH\033[0m\n' >&2
			rc=1
		fi
		rm -f "$tmp"
	else
		printf '\033[1;31m[fetch] Xtensa toolchain: MISSING\033[0m\n' >&2
		rc=1
	fi

	local wheels=("${WHEELS_DIR}"/*.whl)
	if [[ -f "${wheels[0]}" ]]; then
		log "Python wheels: ok (${#wheels[@]} files, $(du -sh "$WHEELS_DIR" | cut -f1))"
	else
		printf '\033[1;31m[fetch] Python wheels: MISSING\033[0m\n' >&2
		rc=1
	fi

	if [[ -f "${VENDOR_DIR}/MANIFEST.sha256" ]]; then
		( cd "$VENDOR_DIR" && sha256sum --quiet -c MANIFEST.sha256 ) ||
			{ printf '\033[1;31m[fetch] MANIFEST.sha256 does not match the files\033[0m\n' >&2; rc=1; }
	else
		warn "MANIFEST.sha256 is missing"
		rc=1
	fi

	return $rc
}

fetch_xtensa() {
	local tarball="${TOOLCHAIN_DIR}/${XTENSA_NAME}.tar.xz"
	if compgen -G "${tarball}.part-*" > /dev/null; then
		log "Xtensa toolchain already vendored (checksums are verified below)"
		return 0
	fi

	log "downloading ${XTENSA_NAME}.tar.xz"
	curl -fL --retry 10 --retry-all-errors --retry-delay 2 -C - -o "$tarball" "$XTENSA_URL"
	echo "${XTENSA_SHA256}  ${tarball}" | sha256sum --quiet -c - ||
		die "download corrupted (checksum mismatch); delete ${tarball} and retry"

	log "splitting into <90MB parts (GitHub rejects larger single files)"
	rm -f "${tarball}.part-"*
	split -b 60m -d --suffix-length=2 "$tarball" "${tarball}.part-"
	rm -f "$tarball"
	ls -l "${tarball}".part-*
}

fetch_pip() {
	# $1 = python version or "" for the running interpreter
	local py="$1"; shift
	local ver_args=()
	if [[ -n "$py" ]]; then ver_args=(--python-version "$py"); fi
	python3 -m pip download --dest "$WHEELS_DIR" --retries 10 --timeout 60 "${ver_args[@]}" "$@"
}

fetch_wheels() {
	local py req
	for py in "${PYTHON_VERSIONS[@]}"; do
		log "downloading Python ${py} wheels"
		# Binary wheels for everything that ships one ...
		if ! fetch_pip "$py" --only-binary=:all: \
				-r "${SCRIPT_DIR}/requirements.txt" -r "${SCRIPT_DIR}/optional-requirements.txt"; then
			# ... and source distributions for the few pure-python packages
			# that only publish an sdist (e.g. empy).
			warn "not every Python ${py} package has a wheel, fetching those as source"
			while read -r req; do
				[[ -z "$req" || "$req" == \#* ]] && continue
				fetch_pip "$py" --only-binary=:all: --no-deps "$req" 2>/dev/null ||
					fetch_pip "" --no-binary=:all: --no-deps "$req" ||
					warn "could not fetch ${req} for Python ${py}"
			done < <(cat "${SCRIPT_DIR}/requirements.txt" "${SCRIPT_DIR}/optional-requirements.txt")
		fi
	done
}

fetch_apt_debs() {
	local dir="${VENDOR_DIR}/apt-debs"
	mkdir -p "$dir"
	local lists=("${SCRIPT_DIR}/apt-gazebo.txt" "${SCRIPT_DIR}/apt-sim.txt")
	[[ "$DO_APT_DEBS_ALL" == "true" ]] && lists=("${SCRIPT_DIR}"/apt-*.txt)

	local pkgs=()
	local f p
	for f in "${lists[@]}"; do
		while read -r p; do
			p="${p%%#*}"; p="${p//[[:space:]]/}"
			[[ -z "$p" ]] && continue
			pkgs+=("$p")
		done < "$f"
	done

	log "downloading .deb files for ${#pkgs[@]} packages into ${dir}"
	log "(needs the OSRF Gazebo repository enabled, see Tools/setup/ubuntu.sh)"
	apt-get install --download-only --no-install-recommends -y \
		-o Dir::Cache::archives="${dir}/" \
		-o Debug::NoLocking=1 \
		"${pkgs[@]}" > /dev/null
	log "downloaded $(ls "${dir}"/*.deb 2>/dev/null | wc -l) .deb files"
}

if [[ "$DO_CHECK" == "true" ]]; then
	check_bundle
	exit $?
fi

if [[ "$MANIFEST_ONLY" == "true" ]]; then
	manifest
	exit 0
fi

if [[ "$DO_TOOLCHAIN" == "true" ]]; then fetch_xtensa; fi
if [[ "$DO_WHEELS" == "true" ]]; then fetch_wheels; fi
if [[ "$DO_APT_DEBS" == "true" ]]; then fetch_apt_debs; fi
manifest
check_bundle
