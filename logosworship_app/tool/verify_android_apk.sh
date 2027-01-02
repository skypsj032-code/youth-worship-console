#!/usr/bin/env bash
set -euo pipefail

EXPECTED_PACKAGE="org.logosworship.app"
EXPECTED_LABEL="LogosWorship"
EXPECTED_ABI="arm64-v8a"
FORBIDDEN_ABIS=("armeabi-v7a" "x86_64" "armeabi" "x86")

usage() {
  cat <<'EOF' >&2
Usage: verify_android_apk.sh <apk-path> [--allow-unsigned] [--expected-sha256 <hex>]

Options:
  --allow-unsigned         Verify metadata/ABI and confirm APK is completely unsigned.
  --expected-sha256 <hex>  Expected signing certificate SHA-256 (overrides LOGOSWORSHIP_CERT_SHA256).
  -h, --help               Show this help message.
EOF
}

fail() {
  echo "[FAIL] $*" >&2
  exit 1
}

info() {
  echo "[INFO] $*"
}

pass() {
  echo "[PASS] $*"
}

normalize_sha256() {
  printf '%s' "$1" | tr -d '[:space:]:' | tr '[:upper:]' '[:lower:]'
}

has_apk_signing_block() {
  local apk_file="$1"
  if command -v python3 >/dev/null 2>&1 && python3 -c 'import sys' >/dev/null 2>&1; then
    python3 - "$apk_file" <<'PY'
import os, struct, sys

path = sys.argv[1]
size = os.path.getsize(path)
if size < 22:
    sys.exit(2)

read_len = min(size, 65535 + 22)
with open(path, 'rb') as f:
    f.seek(size - read_len)
    tail = f.read(read_len)
    eocd_rel = tail.rfind(b'PK\x05\x06')
    if eocd_rel < 0 or eocd_rel + 22 > len(tail):
        sys.exit(2)
    cd_offset = struct.unpack_from('<I', tail, eocd_rel + 16)[0]
    if cd_offset < 24:
        sys.exit(1)
    f.seek(cd_offset - 16)
    magic = f.read(16)
    sys.exit(0 if magic == b'APK Sig Block 42' else 1)
PY
    return $?
  fi

  if command -v perl >/dev/null 2>&1; then
    perl -e '
      use strict; use warnings;
      my $path = shift @ARGV;
      my $size = -s $path;
      exit 2 if !defined($size) || $size < 22;
      open my $fh, "<:raw", $path or exit 2;
      my $read_len = $size < (65535 + 22) ? $size : (65535 + 22);
      seek $fh, $size - $read_len, 0 or exit 2;
      my $buf = "";
      read($fh, $buf, $read_len) == $read_len or exit 2;
      my $idx = rindex($buf, "PK\x05\x06");
      exit 2 if $idx < 0 || $idx + 22 > length($buf);
      my $cd_offset = unpack("V", substr($buf, $idx + 16, 4));
      exit 1 if $cd_offset < 24;
      seek $fh, $cd_offset - 16, 0 or exit 2;
      my $magic = "";
      read($fh, $magic, 16) == 16 or exit 2;
      exit($magic eq "APK Sig Block 42" ? 0 : 1);
    ' "$apk_file"
    return $?
  fi

  return 3
}

# --- Parse arguments ---
APK_PATH=""
ALLOW_UNSIGNED=0
EXPECTED_SHA256_ARG=""
HAS_EXPECTED_SHA256_ARG=0

while (($# > 0)); do
  case "$1" in
    --allow-unsigned)
      ALLOW_UNSIGNED=1
      shift
      ;;
    --expected-sha256)
      if (($# < 2)); then
        fail "Missing value for --expected-sha256"
      fi
      EXPECTED_SHA256_ARG="$2"
      HAS_EXPECTED_SHA256_ARG=1
      shift 2
      ;;
    --expected-sha256=*)
      EXPECTED_SHA256_ARG="${1#*=}"
      HAS_EXPECTED_SHA256_ARG=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    -*)
      usage
      fail "Unknown option: $1"
      ;;
    *)
      if [[ -n "$APK_PATH" ]]; then
        usage
        fail "Unexpected extra positional argument: $1"
      fi
      APK_PATH="$1"
      shift
      ;;
  esac
done

if [[ -z "$APK_PATH" ]]; then
  usage
  fail "Missing required <apk-path> argument."
fi

if [[ ! -f "$APK_PATH" ]]; then
  fail "APK file not found: $APK_PATH"
fi

# --- Resolve expected SHA-256 ---
EXPECTED_SHA256=""
if ((HAS_EXPECTED_SHA256_ARG)); then
  EXPECTED_SHA256="$(normalize_sha256 "$EXPECTED_SHA256_ARG")"
  if [[ -z "$EXPECTED_SHA256" ]]; then
    fail "--expected-sha256 was provided but is empty after normalization."
  fi
elif [[ -n "${LOGOSWORSHIP_CERT_SHA256:-}" ]]; then
  EXPECTED_SHA256="$(normalize_sha256 "$LOGOSWORSHIP_CERT_SHA256")"
fi

if [[ -n "$EXPECTED_SHA256" && ! "$EXPECTED_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
  fail "Expected SHA-256 is not a valid 64-character hex string after normalization: $EXPECTED_SHA256"
fi

# --- Locate Android build-tools (aapt2 & apksigner) ---
find_tools_in_dir() {
  local dir="$1"
  local aapt2_bin=""
  local apksigner_bin=""

  if [[ -x "$dir/aapt2" ]]; then
    aapt2_bin="$dir/aapt2"
  elif [[ -f "$dir/aapt2.exe" ]]; then
    aapt2_bin="$dir/aapt2.exe"
  fi

  if [[ -x "$dir/apksigner" ]]; then
    apksigner_bin="$dir/apksigner"
  elif [[ -f "$dir/apksigner.bat" ]]; then
    apksigner_bin="$dir/apksigner.bat"
  fi

  if [[ -n "$aapt2_bin" && -n "$apksigner_bin" ]]; then
    RESOLVED_BUILD_TOOLS="$dir"
    AAPT2="$aapt2_bin"
    APKSIGNER="$apksigner_bin"
    return 0
  fi
  return 1
}

RESOLVED_BUILD_TOOLS=""
AAPT2=""
APKSIGNER=""

if [[ -n "${BUILD_TOOLS:-}" ]]; then
  if [[ ! -d "$BUILD_TOOLS" ]]; then
    fail "BUILD_TOOLS directory does not exist: $BUILD_TOOLS"
  fi
  find_tools_in_dir "$BUILD_TOOLS" || fail "aapt2 or apksigner not found in BUILD_TOOLS: $BUILD_TOOLS"
else
  SDK_CANDIDATES=()
  if [[ -n "${ANDROID_SDK_ROOT:-}" ]]; then
    SDK_CANDIDATES+=("$ANDROID_SDK_ROOT")
  fi
  if [[ -n "${ANDROID_HOME:-}" && "${ANDROID_HOME:-}" != "${ANDROID_SDK_ROOT:-}" ]]; then
    SDK_CANDIDATES+=("$ANDROID_HOME")
  fi

  if ((${#SDK_CANDIDATES[@]} == 0)); then
    fail "Android build-tools not found. Set BUILD_TOOLS, ANDROID_SDK_ROOT, or ANDROID_HOME."
  fi

  for sdk_root in "${SDK_CANDIDATES[@]}"; do
    bt_parent="$sdk_root/build-tools"
    if [[ ! -d "$bt_parent" ]]; then
      continue
    fi
    while IFS= read -r ver; do
      [[ -z "$ver" ]] && continue
      if find_tools_in_dir "$bt_parent/$ver"; then
        break 2
      fi
    done < <(
      find "$bt_parent" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' \
        | awk '{ base=$0; pre=($0 ~ /-/ ? 0 : 1); sub(/-.*/, "", base); print base "\t" pre "\t" $0 }' \
        | sort -t$'\t' -k1,1Vr -k2,2nr -k3,3r \
        | cut -f3
    )
  done

  if [[ -z "$RESOLVED_BUILD_TOOLS" ]]; then
    fail "No valid build-tools directory containing both aapt2 and apksigner was found under ANDROID_SDK_ROOT/ANDROID_HOME."
  fi
fi

info "Using build-tools: $RESOLVED_BUILD_TOOLS"

# --- Parse version from ../pubspec.yaml ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PUBSPEC_PATH="$SCRIPT_DIR/../pubspec.yaml"

if [[ ! -f "$PUBSPEC_PATH" ]]; then
  fail "pubspec.yaml not found at: $PUBSPEC_PATH"
fi

VERSION_LINE=""
while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
  line="${raw_line%$'\r'}"
  if [[ "$line" =~ ^version:[[:space:]]* ]]; then
    VERSION_LINE="$line"
    break
  fi
done < "$PUBSPEC_PATH"

if [[ -z "$VERSION_LINE" ]]; then
  fail "No 'version:' field found in $PUBSPEC_PATH"
fi

VERSION_VALUE="$(printf '%s' "$VERSION_LINE" | sed -E "s/^version:[[:space:]]*//; s/[[:space:]]+#.*$//; s/^[\"']//; s/[\"']$//; s/[[:space:]]+$//")"

if [[ ! "$VERSION_VALUE" =~ ^([^+[:space:]]+)\+([0-9]+)$ ]]; then
  fail "Malformed version in pubspec.yaml: '$VERSION_VALUE' (expected '<name>+<code>')"
fi

EXPECTED_VERSION_NAME="${BASH_REMATCH[1]}"
EXPECTED_VERSION_CODE="${BASH_REMATCH[2]}"
info "Expected package: $EXPECTED_PACKAGE (versionName='$EXPECTED_VERSION_NAME', versionCode='$EXPECTED_VERSION_CODE')"

# --- Metadata verification via aapt2 ---
info "Inspecting APK badging with aapt2..."
if ! BADGING_RAW="$("$AAPT2" dump badging "$APK_PATH" 2>&1)"; then
  echo "$BADGING_RAW" >&2
  fail "aapt2 dump badging failed."
fi
BADGING="$(printf '%s' "$BADGING_RAW" | tr -d '\r')"

EXPECTED_PKG_PREFIX="package: name='${EXPECTED_PACKAGE}' versionCode='${EXPECTED_VERSION_CODE}' versionName='${EXPECTED_VERSION_NAME}'"
PACKAGE_LINE="$(printf '%s\n' "$BADGING" | grep -E '^package: ' | head -n 1 || true)"
if [[ -z "$PACKAGE_LINE" ]]; then
  fail "No 'package:' line found in aapt2 badging output."
fi
if [[ "$PACKAGE_LINE" != "$EXPECTED_PKG_PREFIX" && "$PACKAGE_LINE" != "$EXPECTED_PKG_PREFIX "* ]]; then
  fail "Package metadata mismatch. Expected prefix: [$EXPECTED_PKG_PREFIX], Actual: [$PACKAGE_LINE]"
fi
pass "Package metadata matches: $EXPECTED_PKG_PREFIX"

if ! printf '%s\n' "$BADGING" | grep -Fxq "application-label:'${EXPECTED_LABEL}'"; then
  ACTUAL_LABEL="$(printf '%s\n' "$BADGING" | grep -E '^application-label:' | head -n 1 || true)"
  fail "Application label mismatch. Expected: [application-label:'${EXPECTED_LABEL}'], Actual: [${ACTUAL_LABEL:-<missing>}]"
fi
pass "Application label matches: $EXPECTED_LABEL"

NATIVE_CODE_LINE="$(printf '%s\n' "$BADGING" | grep -E '^native-code:' | head -n 1 || true)"
if [[ -z "$NATIVE_CODE_LINE" ]]; then
  fail "No 'native-code:' line found in aapt2 badging output."
fi
if [[ "$NATIVE_CODE_LINE" != "native-code: '${EXPECTED_ABI}'" ]]; then
  fail "ABI mismatch in aapt2 badging. Expected: [native-code: '${EXPECTED_ABI}'], Actual: [$NATIVE_CODE_LINE]"
fi
pass "aapt2 native-code is exclusively '$EXPECTED_ABI'"

# --- Inspect APK zip entries for ABI and native libs ---
if command -v zipinfo >/dev/null 2>&1; then
  ZIP_ENTRIES="$(zipinfo -1 "$APK_PATH" | tr -d '\r')"
elif command -v unzip >/dev/null 2>&1; then
  ZIP_ENTRIES="$(unzip -Z1 "$APK_PATH" | tr -d '\r')"
else
  fail "Neither zipinfo nor unzip is available to inspect APK entries."
fi

for forbidden_abi in "${FORBIDDEN_ABIS[@]}"; do
  if printf '%s\n' "$ZIP_ENTRIES" | grep -q "^lib/${forbidden_abi}/"; then
    fail "Forbidden ABI directory found in APK: lib/${forbidden_abi}/"
  fi
done

UNEXPECTED_LIB_ENTRY="$(printf '%s\n' "$ZIP_ENTRIES" | grep '^lib/' | grep -v '/$' | grep -v "^lib/${EXPECTED_ABI}/" | head -n 1 || true)"
if [[ -n "$UNEXPECTED_LIB_ENTRY" ]]; then
  fail "Unexpected native library outside lib/${EXPECTED_ABI}/: $UNEXPECTED_LIB_ENTRY"
fi

if ! printf '%s\n' "$ZIP_ENTRIES" | grep -Fxq "lib/${EXPECTED_ABI}/libflutter.so"; then
  fail "Missing Flutter engine library: lib/${EXPECTED_ABI}/libflutter.so"
fi
if ! printf '%s\n' "$ZIP_ENTRIES" | grep -Fxq "lib/${EXPECTED_ABI}/libapp.so"; then
  fail "Missing Dart AOT library: lib/${EXPECTED_ABI}/libapp.so"
fi
pass "APK lib/ contains only '$EXPECTED_ABI' with libflutter.so and libapp.so"

# --- Signature verification ---
set +e
VERIFY_RAW="$("$APKSIGNER" verify --verbose --min-sdk-version 23 --print-certs "$APK_PATH" 2>&1)"
VERIFY_RC=$?
set -e
VERIFY_OUT="$(printf '%s' "$VERIFY_RAW" | tr -d '\r')"

if ((ALLOW_UNSIGNED)); then
  info "Running in --allow-unsigned mode: verifying APK has no signature."
  if ((VERIFY_RC == 0)); then
    echo "$VERIFY_OUT" >&2
    fail "Expected unsigned APK, but apksigner verify succeeded (debug or arbitrary signature present)."
  fi

  if ! printf '%s\n' "$VERIFY_OUT" | grep -Eiq 'DOES NOT VERIFY|Missing META-INF'; then
    echo "$VERIFY_OUT" >&2
    fail "apksigner failed, but output did not confirm unsigned state (expected 'DOES NOT VERIFY' or 'Missing META-INF')."
  fi

  SIG_META_ENTRY="$(printf '%s\n' "$ZIP_ENTRIES" | grep -Ei '^META-INF/([^/]+\.(RSA|DSA|EC|SF)|SIG-[^/]+)$' | head -n 1 || true)"
  if [[ -n "$SIG_META_ENTRY" ]]; then
    fail "JAR signature entry found in supposedly unsigned APK: $SIG_META_ENTRY"
  fi

  set +e
  has_apk_signing_block "$APK_PATH"
  SIG_BLOCK_RC=$?
  set -e
  if ((SIG_BLOCK_RC == 0)); then
    fail "APK Signing Block ('APK Sig Block 42') found in supposedly unsigned APK."
  elif ((SIG_BLOCK_RC == 2)); then
    fail "Could not parse ZIP EOCD structure while checking for APK Signing Block."
  elif ((SIG_BLOCK_RC == 3)); then
    info "Neither python3 nor perl available; skipped raw APK Signing Block magic check (relied on apksigner and META-INF checks)."
  fi

  if [[ -n "$EXPECTED_SHA256" ]]; then
    info "Skipping certificate SHA-256 comparison in --allow-unsigned mode."
  fi

  pass "APK is verified unsigned (metadata and ARM64 ABI checks passed)."
  exit 0
fi

# Signed mode
if ((VERIFY_RC != 0)); then
  echo "$VERIFY_OUT" >&2
  fail "apksigner verify failed with exit code $VERIFY_RC."
fi

for scheme_line in \
  "Verified using v1 scheme (JAR signing): true" \
  "Verified using v2 scheme (APK Signature Scheme v2): true" \
  "Verified using v3 scheme (APK Signature Scheme v3): true"; do
  if ! printf '%s\n' "$VERIFY_OUT" | grep -Fxq "$scheme_line"; then
    echo "$VERIFY_OUT" >&2
    fail "Missing required signature scheme verification: [$scheme_line]"
  fi
done
pass "Signature schemes v1, v2, and v3 are all verified true."

if ! printf '%s\n' "$VERIFY_OUT" | grep -Fxq "Number of signers: 1"; then
  echo "$VERIFY_OUT" >&2
  fail "Expected exactly 'Number of signers: 1'."
fi
if printf '%s\n' "$VERIFY_OUT" | grep -Eq '^Signer #2\b'; then
  echo "$VERIFY_OUT" >&2
  fail "Unexpected Signer #2 detected."
fi
if printf '%s\n' "$VERIFY_OUT" | grep -iq 'proof-of-rotation'; then
  echo "$VERIFY_OUT" >&2
  fail "Unexpected proof-of-rotation lineage detected."
fi
if printf '%s\n' "$VERIFY_OUT" | grep -Eiq 'CN[[:space:]]*=[[:space:]]*Android Debug'; then
  echo "$VERIFY_OUT" >&2
  fail "APK is signed with Android Debug certificate (forbidden)."
fi
pass "Single signer verified; no Signer #2, proof-of-rotation, or Android Debug CN."

SIGNER_DN="$(printf '%s\n' "$VERIFY_OUT" | grep -E '^(Signer #1|V[0-9.]+ Signer:) certificate DN:' | head -n 1 || true)"
if [[ -n "$SIGNER_DN" ]]; then
  info "$SIGNER_DN"
fi

CERT_SHA256_LINES=()
while IFS= read -r sha_line; do
  if [[ "$sha_line" =~ [^[:space:]] ]]; then
    CERT_SHA256_LINES+=("$sha_line")
  fi
done < <(printf '%s\n' "$VERIFY_OUT" | sed -nE 's/^(Signer #1|V[0-9.]+ Signer:) certificate SHA-256 digest:[[:space:]]*(.+)$/\2/p')

if ((${#CERT_SHA256_LINES[@]} != 1)); then
  echo "$VERIFY_OUT" >&2
  fail "Expected exactly 1 certificate SHA-256 digest line from apksigner output, found ${#CERT_SHA256_LINES[@]}."
fi
CERT_SHA256_RAW="${CERT_SHA256_LINES[0]}"

ACTUAL_SHA256="$(normalize_sha256 "$CERT_SHA256_RAW")"
if [[ ! "$ACTUAL_SHA256" =~ ^[0-9a-f]{64}$ ]]; then
  fail "Extracted certificate SHA-256 is invalid: $ACTUAL_SHA256"
fi

info "Certificate SHA-256: $ACTUAL_SHA256"

if [[ -n "$EXPECTED_SHA256" ]]; then
  if [[ "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
    fail "Certificate SHA-256 mismatch. Expected: $EXPECTED_SHA256, Actual: $ACTUAL_SHA256"
  fi
  pass "Certificate SHA-256 matches expected value."
else
  info "No expected SHA-256 provided (--expected-sha256 or LOGOSWORSHIP_CERT_SHA256); fingerprint printed only."
fi

pass "APK verification succeeded: $APK_PATH"
