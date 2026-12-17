#!/usr/bin/env bash
set -euo pipefail

# Genuine arm64-apple-ios12.0 builder for TetherHost (iOS 12.0 through iOS 27.x).
# Emits LC_BUILD_VERSION platform=2 minos=12.0 without modifying Xcode.app.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
IOS_HOST_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$IOS_HOST_DIR/.." && pwd)"

CONFIG="debug"
VARIANT="single"
SIGN_MODE="unsigned"
EMBED_STDLIB=0

usage() {
  cat <<'EOF'
Usage: build-ios12.sh [options]
  --config debug|bench|release   Build configuration (default: debug)
  --variant single|full          single = app only; full = app + TetherHostShare.appex (default: single)
  --sign                         Sign using Local.xcconfig bundle ID & provisioning profile
  --unsigned                     Build unsigned IPA under dist/ with com.example.tether.host (default)
  --embed-swift-stdlib           Embed Swift 5 stdlib dylibs for iOS 12.0–12.1
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --config) CONFIG="$2"; shift 2 ;;
    --variant) VARIANT="$2"; shift 2 ;;
    --sign) SIGN_MODE="sign"; shift ;;
    --unsigned) SIGN_MODE="unsigned"; shift ;;
    --embed-swift-stdlib) EMBED_STDLIB=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 2 ;;
  esac
done

case "$CONFIG" in
  debug)   SWIFT_OPT_FLAGS=("-Onone" "-DDEBUG") ;;
  bench)   SWIFT_OPT_FLAGS=("-O" "-DDEBUG") ;;
  release) SWIFT_OPT_FLAGS=("-O") ;;
  *) echo "Invalid --config: $CONFIG" >&2; exit 2 ;;
esac

case "$VARIANT" in
  single|full) ;;
  *) echo "Invalid --variant: $VARIANT" >&2; exit 2 ;;
esac

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
BUILD_DIR="$IOS_HOST_DIR/build-ios12"
COPUS_OBJ_DIR="$BUILD_DIR/copus-obj"
COPUS_LIB="$BUILD_DIR/libcopus.a"
STAGE_DIR="$BUILD_DIR/${CONFIG}-${VARIANT}"
APP_DIR="$STAGE_DIR/TetherHost.app"
DIST_DIR="$REPO_ROOT/dist"

mkdir -p "$COPUS_OBJ_DIR" "$STAGE_DIR"

# Resolve bundle ID (never print secrets or personal values)
BUNDLE_ID="com.example.tether.host"
if [[ "$SIGN_MODE" == "sign" ]]; then
  LOCAL_CFG="$IOS_HOST_DIR/Config/Local.xcconfig"
  if [[ -f "$LOCAL_CFG" ]]; then
    PARSED_ID="$(awk -F= '/^[[:space:]]*TETHER_HOST_BUNDLE_ID[[:space:]]*=/{gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2); print $2}' "$LOCAL_CFG" | tail -n1)"
    if [[ -n "$PARSED_ID" ]]; then
      BUNDLE_ID="$PARSED_ID"
    fi
  fi
fi

# 1. Build cached libcopus.a for arm64-apple-ios12.0 (read-only from ../ios/TetherCore/Sources/COpus)
COPUS_SRC="$REPO_ROOT/ios/TetherCore/Sources/COpus"
if [[ ! -f "$COPUS_LIB" ]]; then
  echo "[build-ios12] Compiling COpus (arm64-apple-ios12.0)..."
  COPUS_INC=(
    "-I$COPUS_SRC/config"
    "-I$COPUS_SRC/include"
    "-I$COPUS_SRC/celt"
    "-I$COPUS_SRC/silk"
    "-I$COPUS_SRC/silk/float"
    "-I$COPUS_SRC/src"
  )
  NCPU="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
  find "$COPUS_SRC/celt" "$COPUS_SRC/silk" "$COPUS_SRC/src" -name '*.c' -print0 | \
    xargs -0 -P "$NCPU" -I{} bash -c '
      src="$1"
      obj_dir="$2"
      sdk="$3"
      shift 3
      rel="${src#*COpus/}"
      out="$obj_dir/${rel//\//_}.o"
      xcrun -sdk iphoneos clang \
        -target arm64-apple-ios12.0 \
        -isysroot "$sdk" \
        -O2 -DHAVE_CONFIG_H=1 \
        -Wno-shorten-64-to-32 -Wno-implicit-int-conversion -Wno-sign-conversion \
        "$@" -c "$src" -o "$out"
    ' _ {} "$COPUS_OBJ_DIR" "$SDK_PATH" "${COPUS_INC[@]}"
  xcrun libtool -static -o "$COPUS_LIB" "$COPUS_OBJ_DIR"/*.o
fi

# 2. Prepare clean .app bundle directory
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR"

# 3. Compile Swift sources for TetherHost (arm64-apple-ios12.0)
echo "[build-ios12] Compiling TetherHost ($CONFIG, $VARIANT, arm64-apple-ios12.0)..."
APP_SWIFT_FILES=()
while IFS= read -r f; do
  APP_SWIFT_FILES+=("$f")
done < <(find "$IOS_HOST_DIR/TetherHostCore" "$IOS_HOST_DIR/TetherHost" -name '*.swift' | sort)

xcrun -sdk iphoneos swiftc \
  -parse-as-library \
  -target arm64-apple-ios12.0 \
  -sdk "$SDK_PATH" \
  -module-name TetherHost \
  -swift-version 5 \
  "${SWIFT_OPT_FLAGS[@]}" \
  -import-objc-header "$IOS_HOST_DIR/COpusShim/TetherHost-Bridging-Header.h" \
  -I "$COPUS_SRC/include" \
  -L "$BUILD_DIR" -lcopus \
  -framework Foundation \
  -framework UIKit \
  -framework CoreBluetooth \
  -framework CoreTelephony \
  -framework Contacts \
  -framework CallKit \
  -framework AVFoundation \
  -framework MessageUI \
  -framework Security \
  -framework CoreImage \
  -Xlinker -dead_strip \
  -Xlinker -rpath -Xlinker @executable_path/Frameworks \
  "${APP_SWIFT_FILES[@]}" \
  -o "$APP_DIR/TetherHost"

# 4. Compile Assets.xcassets & LaunchScreen.storyboard
PARTIAL_PLIST="$STAGE_DIR/assetcatalog_generated_info.plist"
xcrun actool \
  --platform iphoneos \
  --minimum-deployment-target 12.0 \
  --target-device iphone \
  --target-device ipad \
  --app-icon AppIcon \
  --accent-color AccentColor \
  --output-partial-info-plist "$PARTIAL_PLIST" \
  --compile "$APP_DIR" \
  "$IOS_HOST_DIR/TetherHost/Resources/Assets.xcassets" >/dev/null

xcrun ibtool \
  --target-device iphone \
  --target-device ipad \
  --minimum-deployment-target 12.0 \
  --compile "$APP_DIR/LaunchScreen.storyboardc" \
  "$IOS_HOST_DIR/TetherHost/Resources/LaunchScreen.storyboard"

# 5. Copy Metadata.appintents if built by Xcode
XCODE_META="$IOS_HOST_DIR/build-xc/Build/Products/Debug-iphoneos/TetherHost.app/Metadata.appintents"
if [[ -d "$XCODE_META" ]]; then
  cp -R "$XCODE_META" "$APP_DIR/Metadata.appintents"
fi

# 6. Copy localizations (en.lproj & fa.lproj)
for lang in en.lproj fa.lproj; do
  mkdir -p "$APP_DIR/$lang"
  cp "$IOS_HOST_DIR/TetherHost/Resources/$lang"/*.strings "$APP_DIR/$lang/"
done

# 7. Copy Fixtures for debug & bench configs ONLY
if [[ "$CONFIG" == "debug" || "$CONFIG" == "bench" ]]; then
  mkdir -p "$APP_DIR/Fixtures"
  cp "$REPO_ROOT/protocol/vectors.json" "$APP_DIR/Fixtures/vectors.json"
  cp "$REPO_ROOT/protocol/fixtures/x.tether.telemetry.json" "$APP_DIR/Fixtures/x.tether.telemetry.json"
  cp "$REPO_ROOT/protocol/fixtures/x.tether.telemetry.delta.json" "$APP_DIR/Fixtures/x.tether.telemetry.delta.json"
  cp "$IOS_HOST_DIR/Fixtures/x.tether.lan.json" "$APP_DIR/Fixtures/x.tether.lan.json"
fi

# 8. Stamp Info.plist & merge actool partial plist
cp "$IOS_HOST_DIR/TetherHost/Resources/Info.plist" "$APP_DIR/Info.plist"
python3 - "$APP_DIR/Info.plist" "$PARTIAL_PLIST" "$BUNDLE_ID" <<'PY'
import plistlib, sys
info_path, partial_path, bundle_id = sys.argv[1], sys.argv[2], sys.argv[3]
with open(info_path, "rb") as f:
    info = plistlib.load(f)
try:
    with open(partial_path, "rb") as f:
        partial = plistlib.load(f)
    for k, v in partial.items():
        info[k] = v
except Exception:
    pass
info["MinimumOSVersion"] = "12.0"
info["CFBundleIdentifier"] = bundle_id
info["CFBundleExecutable"] = "TetherHost"
info["CFBundleName"] = "TetherHost"
info["CFBundleDisplayName"] = "Tether Host"
info["CFBundleShortVersionString"] = "1.3.7"
info["CFBundleVersion"] = "1030799"
info["DTPlatformName"] = "iphoneos"
info["DTSDKName"] = "iphoneos"
with open(info_path, "wb") as f:
    plistlib.dump(info, f, fmt=plistlib.FMT_BINARY)
PY

# 9. Optionally build TetherHostShare.appex for full variant
if [[ "$VARIANT" == "full" ]]; then
  echo "[build-ios12] Compiling TetherHostShare.appex (arm64-apple-ios12.0)..."
  APPEX_DIR="$APP_DIR/PlugIns/TetherHostShare.appex"
  mkdir -p "$APPEX_DIR"

  xcrun -sdk iphoneos swiftc \
    -parse-as-library \
    -target arm64-apple-ios12.0 \
    -sdk "$SDK_PATH" \
    -application-extension \
    -module-name TetherHostShare \
    -swift-version 5 \
    "${SWIFT_OPT_FLAGS[@]}" \
    -framework Foundation \
    -framework UIKit \
    -framework MobileCoreServices \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -Xlinker -dead_strip \
    -Xlinker -rpath -Xlinker @executable_path/../../Frameworks \
    "$IOS_HOST_DIR/TetherHostShare/ShareViewController.swift" \
    -o "$APPEX_DIR/TetherHostShare"

  for lang in en.lproj fa.lproj; do
    mkdir -p "$APPEX_DIR/$lang"
    cp "$IOS_HOST_DIR/TetherHostShare/$lang"/*.strings "$APPEX_DIR/$lang/"
  done

  cp "$IOS_HOST_DIR/TetherHostShare/Info.plist" "$APPEX_DIR/Info.plist"
  python3 - "$APPEX_DIR/Info.plist" "${BUNDLE_ID}.share" <<'PY'
import plistlib, sys
info_path, bundle_id = sys.argv[1], sys.argv[2]
with open(info_path, "rb") as f:
    info = plistlib.load(f)
info["MinimumOSVersion"] = "12.0"
info["CFBundleIdentifier"] = bundle_id
info["CFBundleExecutable"] = "TetherHostShare"
info["CFBundleName"] = "TetherHostShare"
info["CFBundleDisplayName"] = "Tether Host Share"
info["CFBundleShortVersionString"] = "1.3.7"
info["CFBundleVersion"] = "1030799"
info["DTPlatformName"] = "iphoneos"
info["DTSDKName"] = "iphoneos"
with open(info_path, "wb") as f:
    plistlib.dump(info, f, fmt=plistlib.FMT_BINARY)
PY
fi

# 10. Strip local symbols on release builds
if [[ "$CONFIG" == "release" ]]; then
  xcrun strip -x "$APP_DIR/TetherHost"
  if [[ "$VARIANT" == "full" && -f "$APP_DIR/PlugIns/TetherHostShare.appex/TetherHostShare" ]]; then
    xcrun strip -x "$APP_DIR/PlugIns/TetherHostShare.appex/TetherHostShare"
  fi
fi

# 11. Optional Swift 5 stdlib embedding (for iOS 12.0–12.1)
if [[ "$EMBED_STDLIB" -eq 1 ]]; then
  TOOLCHAIN_LIB="$(dirname "$(dirname "$(xcrun -f swiftc)")")/lib/swift-5.0/iphoneos"
  if [[ -d "$TOOLCHAIN_LIB" ]]; then
    mkdir -p "$APP_DIR/Frameworks"
    xcrun swift-stdlib-tool --copy --platform iphoneos --scan-executable "$APP_DIR/TetherHost" \
      --destination "$APP_DIR/Frameworks" --source-libraries "$TOOLCHAIN_LIB" >/dev/null || true
  fi
fi

# 11. Sign OR package unsigned IPA
if [[ "$SIGN_MODE" == "sign" ]]; then
  TMP_ENT="$(mktemp)"
  TMP_SHARE_ENT="$(mktemp)"
  trap 'rm -f "$TMP_ENT" "$TMP_SHARE_ENT"' EXIT

  find_profile() {
    local target_id="$1"
    local xc_prof="$IOS_HOST_DIR/build-xc/Build/Products/Debug-iphoneos/TetherHost.app/embedded.mobileprovision"
    if [[ "$target_id" == "$BUNDLE_ID" && -f "$xc_prof" ]]; then
      echo "$xc_prof"
      return 0
    fi
    local prof_dir="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
    if [[ -d "$prof_dir" ]]; then
      local newest=""
      for p in "$prof_dir"/*.mobileprovision; do
        [[ -f "$p" ]] || continue
        if security cms -D -i "$p" 2>/dev/null | grep -q "\.${target_id}</string>"; then
          newest="$p"
        fi
      done
      if [[ -n "$newest" ]]; then
        echo "$newest"
        return 0
      fi
    fi
    return 1
  }

  SIGN_HASH="$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}')"
  if [[ -z "$SIGN_HASH" ]]; then
    echo "[build-ios12] Error: No Apple Development signing identity found." >&2
    exit 1
  fi

  APP_PROF="$(find_profile "$BUNDLE_ID" || true)"
  if [[ -z "$APP_PROF" ]]; then
    echo "[build-ios12] Error: No matching provisioning profile found." >&2
    exit 1
  fi
  cp "$APP_PROF" "$APP_DIR/embedded.mobileprovision"
  python3 - "$APP_PROF" "$TMP_ENT" <<'PY'
import plistlib, subprocess, sys
raw = subprocess.check_output(["security", "cms", "-D", "-i", sys.argv[1]])
prof = plistlib.loads(raw)
with open(sys.argv[2], "wb") as f:
    plistlib.dump(prof["Entitlements"], f)
PY

  if [[ "$VARIANT" == "full" ]]; then
    APPEX_DIR="$APP_DIR/PlugIns/TetherHostShare.appex"
    SHARE_PROF="$(find_profile "${BUNDLE_ID}.share" || true)"
    if [[ -n "$SHARE_PROF" ]]; then
      cp "$SHARE_PROF" "$APPEX_DIR/embedded.mobileprovision"
      python3 - "$SHARE_PROF" "$TMP_SHARE_ENT" <<'PY'
import plistlib, subprocess, sys
raw = subprocess.check_output(["security", "cms", "-D", "-i", sys.argv[1]])
prof = plistlib.loads(raw)
with open(sys.argv[2], "wb") as f:
    plistlib.dump(prof["Entitlements"], f)
PY
      codesign --force --sign "$SIGN_HASH" --entitlements "$TMP_SHARE_ENT" --timestamp=none "$APPEX_DIR"
    else
      codesign --force --sign "$SIGN_HASH" --timestamp=none "$APPEX_DIR"
    fi
  fi

  if [[ -d "$APP_DIR/Frameworks" ]]; then
    for dylib in "$APP_DIR/Frameworks"/*.dylib; do
      [[ -f "$dylib" ]] || continue
      codesign --force --sign "$SIGN_HASH" --timestamp=none "$dylib"
    done
  fi

  codesign --force --sign "$SIGN_HASH" --entitlements "$TMP_ENT" --timestamp=none "$APP_DIR"
  echo "[build-ios12] Signed bundle ready: $APP_DIR"
else
  rm -rf "$APP_DIR/_CodeSignature" "$APP_DIR/embedded.mobileprovision"
  if [[ -d "$APP_DIR/PlugIns/TetherHostShare.appex" ]]; then
    rm -rf "$APP_DIR/PlugIns/TetherHostShare.appex/_CodeSignature" \
           "$APP_DIR/PlugIns/TetherHostShare.appex/embedded.mobileprovision"
  fi
  mkdir -p "$DIST_DIR"
  PAYLOAD_ROOT="$STAGE_DIR/ipa-root"
  rm -rf "$PAYLOAD_ROOT"
  mkdir -p "$PAYLOAD_ROOT/Payload"
  cp -R "$APP_DIR" "$PAYLOAD_ROOT/Payload/TetherHost.app"
  if [[ "$VARIANT" == "single" ]]; then
    IPA_PATH="$DIST_DIR/TetherHost-SingleID-iOS-unsigned.ipa"
  else
    IPA_PATH="$DIST_DIR/TetherHost-iOS-unsigned.ipa"
  fi
  rm -f "$IPA_PATH"
  if [[ "$CONFIG" == "release" ]]; then
    (cd "$PAYLOAD_ROOT" && zip -9rqy "$IPA_PATH" Payload)
  else
    (cd "$PAYLOAD_ROOT" && zip -rqy "$IPA_PATH" Payload)
  fi
  echo "[build-ios12] Unsigned IPA ready: $IPA_PATH"
fi
