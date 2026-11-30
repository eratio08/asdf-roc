#!/usr/bin/env bash

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$root/lib/utils.bash"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
downloaded_urls="$tmpdir/downloaded-urls"

if command -v sha256sum >/dev/null 2>&1; then
	artifact_sha="$(printf 'fake roc archive\n' | sha256sum | awk '{print $1}')"
else
	artifact_sha="$(printf 'fake roc archive\n' | shasum -a 256 | awk '{print $1}')"
fi

mock_release_data="$(
	cat <<EOF
{
  "assets": [
    {
      "name": "roc-linux_arm64-1.2.3.tar.gz",
      "digest": "sha256:$artifact_sha",
      "browser_download_url": "https://downloads.invalid/roc-linux_arm64-1.2.3.tar.gz"
    },
    {
      "name": "roc-linux_x86_64-1.2.3.tar.gz",
      "digest": "sha256:$artifact_sha",
      "browser_download_url": "https://downloads.invalid/roc-linux_x86_64-1.2.3.tar.gz"
    },
    {
      "name": "roc-macos_apple_silicon-1.2.3.tar.gz",
      "digest": "sha256:$artifact_sha",
      "browser_download_url": "https://downloads.invalid/roc-macos_apple_silicon-1.2.3.tar.gz"
    },
    {
      "name": "roc-macos_x86_64-1.2.3.tar.gz",
      "digest": "sha256:$artifact_sha",
      "browser_download_url": "https://downloads.invalid/roc-macos_x86_64-1.2.3.tar.gz"
    }
  ]
}
EOF
)"

curl() {
	if [[ "$*" == *"api.github.com/repos/roc-lang/nightlies/releases/tags/404"* ]]; then
		printf '404'
		printf 'curl: mock HTTP 404\n' >&2
		return 22
	fi
	if [[ "$*" == *"api.github.com/repos/roc-lang/roc/releases/tags/1.2.3"* ]]; then
		if [[ "$*" == *"-w %{http_code}"* ]]; then
			printf '200'
			return
		fi
		printf '%s\n' "$mock_release_data"
		return
	fi

	local output=""
	local download_url=""
	while (($#)); do
		if [ "$1" = "-o" ]; then
			output="$2"
			shift 2
		else
			download_url="$1"
			shift
		fi
	done

	printf 'fake roc archive\n' >"$output"
	printf '%s\n' "$download_url" >>"$downloaded_urls"
}

uname() {
	case "$1" in
	-s) printf '%s\n' "$MOCK_OS" ;;
	-m) printf '%s\n' "$MOCK_ARCH" ;;
	*) return 1 ;;
	esac
}

get_repo_for_version() {
	printf '%s\n' "$GH_REPO"
}

if github_release_exists "$GH_REPO" 1.2.3; then
	:
else
	printf 'Expected stable release to exist\n' >&2
	exit 1
fi

if github_release_exists "$GH_NIGHTLY_REPO" 404 2>"$tmpdir/404.stderr"; then
	printf 'Expected nightly release lookup to return 404\n' >&2
	exit 1
fi
[ ! -s "$tmpdir/404.stderr" ]

test_download() {
	MOCK_OS="$1"
	MOCK_ARCH="$2"
	local expected_asset="$3"
	download_release "1.2.3" "$tmpdir/roc.tar.gz"
	local actual_url
	actual_url="$(tail -n 1 "$downloaded_urls")"
	[ "$actual_url" = "https://downloads.invalid/$expected_asset" ] || {
		printf 'Expected %s, got %s\n' "$expected_asset" "$actual_url" >&2
		exit 1
	}
}

test_download Linux x86_64 roc-linux_x86_64-1.2.3.tar.gz
test_download Linux aarch64 roc-linux_arm64-1.2.3.tar.gz
test_download Darwin x86_64 roc-macos_x86_64-1.2.3.tar.gz
test_download Darwin arm64 roc-macos_apple_silicon-1.2.3.tar.gz

bad_release_data="${mock_release_data//$artifact_sha/0000000000000000000000000000000000000000000000000000000000000000}"
if (
	mock_release_data="$bad_release_data"
	download_release "1.2.3" "$tmpdir/mismatch.tar.gz"
); then
	printf 'Expected checksum verification to fail\n' >&2
	exit 1
fi
[ ! -e "$tmpdir/mismatch.tar.gz" ]
