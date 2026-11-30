#!/usr/bin/env bash

set -euo pipefail

GH_REPO="https://github.com/roc-lang/roc"
GH_NIGHTLY_REPO="https://github.com/roc-lang/nightlies"
TOOL_NAME="roc"
TOOL_TEST="roc --version"

fail() {
	echo -e "asdf-$TOOL_NAME: $*"
	exit 1
}

curl_opts=(-fsSL)

if [ -n "${GITHUB_API_TOKEN:-}" ]; then
	curl_opts=("${curl_opts[@]}" -H "Authorization: token $GITHUB_API_TOKEN")
fi

list_github_releases() {
	local repo="${1:-$GH_NIGHTLY_REPO}"
	local page_size="${2:-100}"
	local api_url
	api_url="${repo/https:\/\/github.com/https://api.github.com/repos}"
	api_url="${api_url}/releases"

	curl "${curl_opts[@]}" "${api_url}?per_page=${page_size}" |
		grep -oE '"tag_name": "[^"]+"' |
		cut -d'"' -f4 |
		sed 's/^v//'
}

github_release_exists() {
	local repo="$1"
	local version="$2"
	local api_url http_status
	api_url="${repo/https:\/\/github.com/https://api.github.com/repos}"
	api_url="${api_url}/releases/tags/${version}"

	http_status=$(curl "${curl_opts[@]}" -o /dev/null -w '%{http_code}' "$api_url" 2>/dev/null || true)
	case "$http_status" in
	200) return 0 ;;
	404) return 1 ;;
	*) fail "Could not check release $version in $(basename "$repo") (HTTP ${http_status:-unknown})" ;;
	esac
}

list_all_versions() {
	{
		list_github_releases "$GH_NIGHTLY_REPO" 10
		list_github_releases "$GH_REPO"
	} | awk '!seen[$0]++' | sed '1!G;h;$!d'
}

get_repo_for_version() {
	local version="$1"
	if github_release_exists "$GH_NIGHTLY_REPO" "$version"; then
		echo "$GH_NIGHTLY_REPO"
	elif github_release_exists "$GH_REPO" "$version"; then
		echo "$GH_REPO"
	else
		echo "$GH_REPO"
	fi
}

get_release_asset_from_github() {
	local repo="$1"
	local version="$2"
	local os="$3"
	local arch="$4"

	local api_url asset_name release_data asset_info url expected_sha
	api_url="${repo/https:\/\/github.com/https://api.github.com/repos}"
	api_url="${api_url}/releases/tags/${version}"
	asset_name="roc-${os}_${arch}-${version}.tar.gz"

	release_data=$(curl "${curl_opts[@]}" "$api_url") || fail "Could not read release metadata for $TOOL_NAME $version"

	asset_info=$(printf '%s\n' "$release_data" |
		awk -v asset_name="$asset_name" '
			index($0, "\"name\": \"" asset_name "\"") { asset_found = 1 }
			asset_found && index($0, "\"digest\": \"sha256:") {
				digest = $0
				sub(/^.*"digest": "sha256:/, "", digest)
				sub(/".*$/, "", digest)
			}
			asset_found && index($0, "\"browser_download_url\": \"") {
				url = $0
				sub(/^.*"browser_download_url": "/, "", url)
				sub(/".*$/, "", url)
				printf "%s|%s\n", url, digest
				found = 1
				exit
			}
			END {
				if (!found) {
					exit 1
				}
			}
		') || return 1
	IFS='|' read -r url expected_sha <<<"$asset_info"

	if [ -z "$expected_sha" ] && [ "$version" = "0.1.0" ]; then
		case "${os}_${arch}" in
		linux_arm64) expected_sha="635c38a0128fdc77cfe4f225ecd2e213e24f04fe65e3ccbafea5ca20e041d01f" ;;
		linux_x86_64) expected_sha="40f3e43f762dbf18597201739a6f645badcd05edbf9ea353805c5453a9336cfd" ;;
		macos_apple_silicon) expected_sha="6143ed7eb2b5bebaefa6c4b48f97dede0e97644d4fde076b6258076cbecfc504" ;;
		macos_x86_64) expected_sha="12ac24a0eea147134d74b060746388e7f1981db996c2fbeb47c21f2fafd9ca45" ;;
		esac
	fi

	printf '%s|%s\n' "$url" "$expected_sha"
}

download_release() {
	local version="$1"
	local filename="$2"
	local repo os arch asset_info url expected_sha

	repo=$(get_repo_for_version "$version")
	os=$(uname -s)
	arch=$(uname -m)
	case "$os" in
	Linux*) os="linux" ;;
	Darwin*) os="macos" ;;
	*) fail "Unsupported operating system: $os" ;;
	esac

	case "$arch" in
	x86_64) ;;
	arm64 | aarch64)
		if [ "$os" = "macos" ]; then
			arch="apple_silicon"
		else
			arch="arm64"
		fi
		;;
	*) fail "Unsupported architecture: $arch" ;;
	esac

	asset_info=$(get_release_asset_from_github "$repo" "$version" "$os" "$arch") ||
		fail "Could not find release asset for $TOOL_NAME $version (${os}_${arch})"
	IFS='|' read -r url expected_sha <<<"$asset_info"

	echo "* Downloading $TOOL_NAME release $version from $(basename "$repo")..."
	curl "${curl_opts[@]}" --proto '=https' --tlsv1.2 -o "$filename" -C - "$url" ||
		fail "Could not download $url"

	verify_sha256_checksum "$filename" "$expected_sha"
}

verify_sha256_checksum() {
	local filename="$1"
	local expected_sha="$2"
	local actual_sha

	if [ -z "$expected_sha" ]; then
		echo "No SHA-256 checksum published; skipping verification." >&2
		return
	fi

	if command -v sha256sum >/dev/null 2>&1; then
		actual_sha=$(sha256sum "$filename" | awk '{print $1}')
	elif command -v shasum >/dev/null 2>&1; then
		actual_sha=$(shasum -a 256 "$filename" | awk '{print $1}')
	else
		rm -f "$filename"
		fail "No SHA-256 tool found to verify $filename"
	fi

	if [ "$expected_sha" != "$actual_sha" ]; then
		rm -f "$filename"
		fail "SHA-256 mismatch for $filename. Expected $expected_sha, got $actual_sha"
	fi
}

install_version() {
	local install_type="$1"
	local version="$2"
	local install_path="${3%/bin}/bin"

	if [ "$install_type" != "version" ]; then
		fail "asdf-$TOOL_NAME supports release installs only"
	fi

	(
		mkdir -p "$install_path"
		cp -r "$ASDF_DOWNLOAD_PATH"/* "$install_path"

		# TODO: Assert roc executable exists.
		local tool_cmd
		tool_cmd="$(echo "$TOOL_TEST" | cut -d' ' -f1)"
		test -x "$install_path/$tool_cmd" || fail "Expected $install_path/$tool_cmd to be executable."

		echo "$TOOL_NAME $version installation was successful!"
	) || (
		rm -rf "$install_path"
		fail "An error occurred while installing $TOOL_NAME $version."
	)
}
