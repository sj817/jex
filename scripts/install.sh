#!/usr/bin/env sh
set -eu

REPO="sj817/jex"
INSTALL_DIR="${JEX_HOME:-$HOME/.jex}"
BIN_DIR="$INSTALL_DIR/bin"

detect_platform() {
  os="$(uname -s)"
  arch="$(uname -m)"
  case "$os" in
    Linux) os_label="linux" ;;
    Darwin) os_label="macos" ;;
    *) echo "jex install: unsupported OS: $os" >&2; exit 1 ;;
  esac
  case "$arch" in
    x86_64|amd64) arch_label="x64" ;;
    arm64|aarch64) arch_label="arm64" ;;
    *) echo "jex install: unsupported architecture: $arch" >&2; exit 1 ;;
  esac
  printf '%s-%s' "$os_label" "$arch_label"
}

resolve_tag() {
  if [ -n "${JEX_VERSION:-}" ]; then
    printf '%s' "$JEX_VERSION"
    return
  fi
  api_url="https://api.github.com/repos/$REPO/releases?per_page=1"
  json="$(curl -fsSL -H 'Accept: application/vnd.github+json' "$api_url")"
  tag="$(printf '%s' "$json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([^"]*)".*//p' | head -n 1)"
  if [ -z "$tag" ]; then
    echo "jex install: failed to resolve latest release tag" >&2
    exit 1
  fi
  printf '%s' "$tag"
}

sha256_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    echo "jex install: neither sha256sum nor shasum found" >&2
    exit 1
  fi
}

LABEL="$(detect_platform)"
case "$LABEL" in
  linux-x64|linux-arm64|macos-arm64) ;;
  *) echo "jex install: no prebuilt release archive for $LABEL" >&2; exit 1 ;;
esac

TAG="$(resolve_tag)"
PKG="jex-${TAG}-${LABEL}"
ARCHIVE="${PKG}.tar.gz"
BASE_URL="https://github.com/$REPO/releases/download/$TAG"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

echo "Installing Jex $TAG ($LABEL) into $INSTALL_DIR ..."
curl -fsSL "$BASE_URL/$ARCHIVE" -o "$TMP_DIR/$ARCHIVE"
curl -fsSL "$BASE_URL/SHA256SUMS.txt" -o "$TMP_DIR/SHA256SUMS.txt"

EXPECTED="$(awk -v f="$ARCHIVE" '$2 == f || $2 == "*"f {print $1; exit}' "$TMP_DIR/SHA256SUMS.txt")"
if [ -z "$EXPECTED" ]; then
  echo "jex install: checksum entry missing for $ARCHIVE" >&2
  exit 1
fi
ACTUAL="$(sha256_file "$TMP_DIR/$ARCHIVE")"
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "jex install: SHA256 mismatch for $ARCHIVE" >&2
  echo "  expected: $EXPECTED" >&2
  echo "  actual:   $ACTUAL" >&2
  exit 1
fi

mkdir -p "$INSTALL_DIR" "$BIN_DIR"
tar -xzf "$TMP_DIR/$ARCHIVE" -C "$TMP_DIR"
rm -rf "$INSTALL_DIR/current"
mv "$TMP_DIR/$PKG" "$INSTALL_DIR/current"
chmod +x "$INSTALL_DIR/current/bin/jex-gen"

printf '#!/usr/bin/env sh
exec node "%s/current/jex.ts" "$@"
' "$INSTALL_DIR" > "$BIN_DIR/jex"
chmod +x "$BIN_DIR/jex"

echo "Installed Jex $TAG to $INSTALL_DIR/current"
echo "Ensure $BIN_DIR is on your PATH:"
echo "  export PATH=\"$BIN_DIR:$PATH\""
