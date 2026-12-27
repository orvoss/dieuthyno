#!/usr/bin/env bash
set -euo pipefail

# Sets up Deskflow Trusted Wi-Fi Auto-Connect in dieuthyno on macOS:
#   1. Builds and installs /Applications/dieuthyno.app (from this repo or GitHub Releases)
#   2. Configures dieuthyno Deskflow Auto-Connect (trusted SSIDs, grace period, launch mode)
#   3. Configures Deskflow.conf (startCoreWithGui=true, autoHide=true) and disables any
#      user Deskflow LaunchAgents so dieuthyno controls when Deskflow runs
#   4. Launches dieuthyno and prints the one-time macOS Location Services finish step

REPO_SLUG="orvoss/dieuthyno"
BUNDLE_ID="com.orvoss.dieuthyno"
CONFIG_KEY="dieuthyno.utility.deskflow.configuration"
APP_DEST="/Applications/dieuthyno.app"

SCRIPT_SOURCE="${BASH_SOURCE[0]:-}"
if [[ -n "$SCRIPT_SOURCE" && -f "$SCRIPT_SOURCE" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_SOURCE")" && pwd)"
  REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
else
  SCRIPT_DIR=""
  REPO_ROOT=""
fi

SSIDS=()
REPLACE_SSIDS=0
GRACE_MINUTES=""
LAUNCH_MODE=""
INSTALL_MODE="auto"
BUILD_ARCH=""
CONFIGURE_DESKFLOW=1
OPEN_LOCATION_SETTINGS=0

usage() {
  cat <<'EOF'
Usage: setup-deskflow-autoconnect.sh [options]

Configures dieuthyno to automatically start Deskflow on trusted Wi-Fi networks
and quit Deskflow after being off those networks for a grace period.

Options:
  --ssid <NAME>              Trusted Wi-Fi SSID (repeatable; default: ThinAir)
  --replace-ssids            Replace existing trusted SSIDs instead of merging
  --grace-minutes <1-60>     Minutes off trusted Wi-Fi before quitting
                             (default: keep the saved value, or 5)
  --mode <app|headless>      Deskflow launch mode:
                               app      - launches/quits Deskflow.app (default)
                               headless - runs headless deskflow-core (no extra tray icon)
  --build                    Build and install /Applications/dieuthyno.app from this checkout
  --from-release             Download and install latest dieuthyno.app from GitHub Releases
  --skip-install             Do not build or download dieuthyno.app; only configure and relaunch
  --arch <ARCH>              Target arch for --build (arm64, x86_64, universal; default: host arch)
  --no-deskflow-config       Skip updating Deskflow.conf and Deskflow LaunchAgents
  --open-location-settings   Open System Settings -> Location Services at the end
  -h, --help                 Show this help message

Examples:
  bash scripts/setup-deskflow-autoconnect.sh
  bash scripts/setup-deskflow-autoconnect.sh --ssid "ThinAir" --grace-minutes 5
  bash scripts/setup-deskflow-autoconnect.sh --ssid "ThinAir" --mode headless
  bash scripts/setup-deskflow-autoconnect.sh --from-release --ssid "ThinAir"
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ssid)
      [[ $# -ge 2 ]] || { echo "Error: --ssid requires a value." >&2; exit 1; }
      SSIDS+=("$2")
      shift 2
      ;;
    --replace-ssids)
      REPLACE_SSIDS=1
      shift
      ;;
    --grace-minutes)
      [[ $# -ge 2 ]] || { echo "Error: --grace-minutes requires a value." >&2; exit 1; }
      GRACE_MINUTES="$2"
      shift 2
      ;;
    --mode|--launch-mode)
      [[ $# -ge 2 ]] || { echo "Error: $1 requires a value (app or headless)." >&2; exit 1; }
      case "$2" in
        app)
          LAUNCH_MODE="app"
          ;;
        headless|headlessCore|headless-core)
          LAUNCH_MODE="headlessCore"
          ;;
        *)
          echo "Error: invalid launch mode '$2'. Use 'app' or 'headless'." >&2
          exit 1
          ;;
      esac
      shift 2
      ;;
    --build)
      INSTALL_MODE="build"
      shift
      ;;
    --from-release)
      INSTALL_MODE="release"
      shift
      ;;
    --skip-install)
      INSTALL_MODE="skip"
      shift
      ;;
    --arch)
      [[ $# -ge 2 ]] || { echo "Error: --arch requires a value." >&2; exit 1; }
      BUILD_ARCH="$2"
      shift 2
      ;;
    --no-deskflow-config)
      CONFIGURE_DESKFLOW=0
      shift
      ;;
    --open-location-settings)
      OPEN_LOCATION_SETTINGS=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option '$1'." >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: this script must be run on macOS (detected: $(uname -s))." >&2
  exit 1
fi

if [[ -n "$GRACE_MINUTES" ]] && { ! [[ "$GRACE_MINUTES" =~ ^[0-9]+$ ]] || (( GRACE_MINUTES < 1 || GRACE_MINUTES > 60 )); }; then
  echo "Error: --grace-minutes must be an integer between 1 and 60 (got '$GRACE_MINUTES')." >&2
  exit 1
fi

if [[ ${#SSIDS[@]} -eq 0 ]]; then
  SSIDS=("ThinAir")
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/dieuthyno-deskflow-setup.XXXXXX")"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

stop_process_gracefully() {
  local proc_name="$1"
  if ! pgrep -x "$proc_name" >/dev/null 2>&1; then
    return 0
  fi
  echo "    Stopping running ${proc_name}..."
  pkill -TERM -x "$proc_name" >/dev/null 2>&1 || true
  local waited=0
  while pgrep -x "$proc_name" >/dev/null 2>&1 && (( waited < 30 )); do
    sleep 0.1
    waited=$((waited + 1))
  done
  if pgrep -x "$proc_name" >/dev/null 2>&1; then
    pkill -KILL -x "$proc_name" >/dev/null 2>&1 || true
    sleep 0.2
  fi
}

app_has_location_usage_key() {
  local app_path="$1"
  local plist_path="${app_path}/Contents/Info.plist"
  [[ -f "$plist_path" ]] || return 1
  /usr/libexec/PlistBuddy -c "Print :NSLocationWhenInUseUsageDescription" "$plist_path" >/dev/null 2>&1
}

install_app_bundle() {
  local src_app="$1"
  if [[ -w "/Applications" && ( ! -e "$APP_DEST" || -w "$APP_DEST" ) ]]; then
    rm -rf "$APP_DEST"
    ditto "$src_app" "$APP_DEST"
    xattr -dr com.apple.quarantine "$APP_DEST" >/dev/null 2>&1 || true
  else
    echo "    Installing into /Applications requires administrator privileges..."
    sudo rm -rf "$APP_DEST"
    sudo ditto "$src_app" "$APP_DEST"
    sudo xattr -dr com.apple.quarantine "$APP_DEST" >/dev/null 2>&1 || true
  fi
}

install_from_local_build() {
  local bundle_script="${REPO_ROOT:+${REPO_ROOT}/scripts/bundle-app.sh}"
  if [[ -z "$bundle_script" || ! -f "$bundle_script" ]]; then
    echo "Error: scripts/bundle-app.sh not found. Run from a dieuthyno checkout or pass --from-release." >&2
    exit 1
  fi
  if ! command -v swift >/dev/null 2>&1; then
    echo "Error: swift is not installed. Install Xcode Command Line Tools or pass --from-release." >&2
    exit 1
  fi
  local arch="${BUILD_ARCH:-$(uname -m)}"
  echo "==> Building dieuthyno.app locally (ARCH=${arch})..."
  if [[ -z "${DIEUTHYNO_CODESIGN_IDENTITY:-}" ]]; then
    echo "    Note: DIEUTHYNO_CODESIGN_IDENTITY is unset (ad-hoc signing)."
    echo "    Tip: set DIEUTHYNO_CODESIGN_IDENTITY to a local code-signing cert to keep"
    echo "    macOS Location & Accessibility permissions across future local rebuilds."
  fi
  ARCH="$arch" bash "$bundle_script"
  echo "==> Installing ${REPO_ROOT}/build/dieuthyno.app to ${APP_DEST}..."
  install_app_bundle "${REPO_ROOT}/build/dieuthyno.app"
}

install_from_github_release() {
  local manifest_url="https://github.com/${REPO_SLUG}/releases/download/latest/release.json"
  local manifest_path="${TMP_DIR}/release.json"
  local zip_path="${TMP_DIR}/dieuthyno.app.zip"
  local extract_dir="${TMP_DIR}/extracted"

  echo "==> Fetching latest dieuthyno release manifest..."
  curl -fsSL "$manifest_url" -o "$manifest_path"

  local parsed
  parsed="$(osascript -l JavaScript - "$manifest_path" <<'JXA'
ObjC.import('Foundation');
function run(argv) {
  const text = ObjC.unwrap(
    $.NSString.stringWithContentsOfFileEncodingError(argv[0], $.NSUTF8StringEncoding, null)
  );
  const manifest = JSON.parse(text);
  const url = manifest.downloadURL || '';
  const sha = manifest.sha256 || '';
  const shortSha = manifest.shortSha || '';
  const buildNumber = manifest.buildNumber != null ? String(manifest.buildNumber) : '';
  return [url, sha, shortSha, buildNumber].join('\t');
}
JXA
)"

  local download_url expected_sha short_sha build_number
  IFS=$'\t' read -r download_url expected_sha short_sha build_number <<< "$parsed"

  if [[ -z "$download_url" || -z "$expected_sha" ]]; then
    echo "Error: release.json is missing downloadURL or sha256." >&2
    exit 1
  fi

  echo "    Downloading build #${build_number:-?} (${short_sha:-latest})..."
  curl -fsSL "$download_url" -o "$zip_path"

  local actual_sha
  actual_sha="$(shasum -a 256 "$zip_path" | awk '{print $1}')"
  if [[ "$actual_sha" != "$expected_sha" ]]; then
    echo "Error: SHA-256 verification failed for ${download_url}." >&2
    echo "  Expected: ${expected_sha}" >&2
    echo "  Actual:   ${actual_sha}" >&2
    exit 1
  fi
  echo "    SHA-256 verified."

  mkdir -p "$extract_dir"
  ditto -xk "$zip_path" "$extract_dir"
  if [[ ! -d "${extract_dir}/dieuthyno.app" ]]; then
    echo "Error: extracted archive does not contain dieuthyno.app." >&2
    exit 1
  fi

  echo "==> Installing dieuthyno.app to ${APP_DEST}..."
  install_app_bundle "${extract_dir}/dieuthyno.app"
}

update_deskflow_conf() {
  local conf_path="$1"
  local backup_path="${conf_path}.bak.$(date +%Y%m%d%H%M%S)"
  cp "$conf_path" "$backup_path"

  local tmp_conf="${TMP_DIR}/Deskflow.conf.new"
  awk '
    function flush_gui_keys() {
      if (!seen_start) {
        print "startCoreWithGui=true"
        seen_start = 1
      }
      if (!seen_hide) {
        print "autoHide=true"
        seen_hide = 1
      }
    }
    BEGIN {
      in_gui = 0
      had_gui = 0
      seen_start = 0
      seen_hide = 0
    }
    {
      raw = $0
      sub(/\r$/, "", raw)
      trimmed = raw
      gsub(/^[ \t]+|[ \t]+$/, "", trimmed)
      lower = tolower(trimmed)

      if (trimmed ~ /^\[[^]]+\]$/) {
        if (in_gui) {
          flush_gui_keys()
          in_gui = 0
        }
        if (lower == "[gui]") {
          in_gui = 1
          had_gui = 1
        }
        print raw
        next
      }

      if (lower ~ /^section[ \t]*:/) {
        if (in_gui) {
          flush_gui_keys()
          in_gui = 0
        }
        print raw
        next
      }

      if (in_gui && lower ~ /^startcorewithgui[ \t]*=/) {
        if (!seen_start) {
          print "startCoreWithGui=true"
          seen_start = 1
        }
        next
      }

      if (in_gui && lower ~ /^autohide[ \t]*=/) {
        if (!seen_hide) {
          print "autoHide=true"
          seen_hide = 1
        }
        next
      }

      print raw
    }
    END {
      if (in_gui) {
        flush_gui_keys()
      } else if (!had_gui) {
        print ""
        print "[gui]"
        flush_gui_keys()
      }
    }
  ' "$conf_path" > "$tmp_conf"

  mv "$tmp_conf" "$conf_path"
  echo "    Updated ${conf_path} (startCoreWithGui=true, autoHide=true)"
  echo "    Backup saved to ${backup_path}"
}

# 1. Check Deskflow installation
echo "==> Checking Deskflow installation..."
DESKFLOW_APP=""
for candidate in "/Applications/Deskflow.app" "${HOME}/Applications/Deskflow.app"; do
  if [[ -d "$candidate" ]]; then
    DESKFLOW_APP="$candidate"
    break
  fi
done

if [[ -n "$DESKFLOW_APP" ]]; then
  echo "    Found Deskflow at ${DESKFLOW_APP}"
  if [[ -x "${DESKFLOW_APP}/Contents/MacOS/deskflow-core" ]]; then
    echo "    Found deskflow-core binary."
  fi
else
  echo "    Warning: Deskflow.app not found in /Applications or ~/Applications."
  echo "    Install Deskflow (https://github.com/deskflow/deskflow/releases/latest or 'brew install --cask deskflow')."
fi

# 2. Decide install mode
if [[ "$INSTALL_MODE" == "auto" ]]; then
  if [[ -n "$REPO_ROOT" && -f "${REPO_ROOT}/scripts/bundle-app.sh" ]] && command -v swift >/dev/null 2>&1; then
    INSTALL_MODE="build"
  elif app_has_location_usage_key "$APP_DEST"; then
    INSTALL_MODE="skip"
  else
    INSTALL_MODE="release"
  fi
fi

# 3. Quit running dieuthyno so preferences and app replacement never race
echo "==> Preparing dieuthyno..."
stop_process_gracefully "dieuthyno"

case "$INSTALL_MODE" in
  build)
    install_from_local_build
    ;;
  release)
    install_from_github_release
    ;;
  skip)
    echo "==> Skipping dieuthyno.app install (--skip-install or compatible app already in ${APP_DEST})."
    ;;
esac

APP_SUPPORTS_AUTOCONNECT=1
if [[ ! -d "$APP_DEST" ]]; then
  echo "    Warning: ${APP_DEST} was not found."
  APP_SUPPORTS_AUTOCONNECT=0
elif ! app_has_location_usage_key "$APP_DEST"; then
  echo "    Warning: ${APP_DEST} does not include NSLocationWhenInUseUsageDescription yet."
  echo "    Make sure you build/update from a commit containing Deskflow Trusted Wi-Fi Auto-Connect."
  APP_SUPPORTS_AUTOCONNECT=0
fi

# 4. Write DeskflowConfiguration into dieuthyno UserDefaults
echo "==> Configuring dieuthyno Deskflow Auto-Connect..."
EXISTING_PLIST="${TMP_DIR}/dieuthyno-defaults.plist"
defaults export "$BUNDLE_ID" "$EXISTING_PLIST" >/dev/null 2>&1 || true
# Before the first dieuthyno launch the old orvios settings have not been migrated yet, and
# writing the key here would make the app skip them.
LEGACY_PLIST="${TMP_DIR}/orvios-defaults.plist"
defaults export "com.orvoss.orvios" "$LEGACY_PLIST" >/dev/null 2>&1 || true

UPDATED_JSON="$(osascript -l JavaScript - \
  "$EXISTING_PLIST" \
  "$CONFIG_KEY" \
  "$GRACE_MINUTES" \
  "$LAUNCH_MODE" \
  "$REPLACE_SSIDS" \
  "$LEGACY_PLIST" \
  "${SSIDS[@]}" <<'JXA'
ObjC.import('Foundation');

function isObjCNil(obj) {
  return obj === null || obj === undefined || (typeof obj.isNil === 'function' && obj.isNil());
}

function normalizeSSIDList(list) {
  const seen = new Set();
  const out = [];
  for (const raw of list) {
    if (typeof raw !== 'string') continue;
    const cleaned = raw.trim();
    if (!cleaned) continue;
    const key = cleaned.toLowerCase();
    if (!seen.has(key)) {
      seen.add(key);
      out.push(cleaned);
    }
  }
  return out;
}

function readConfig(dict, key) {
  if (isObjCNil(dict)) return null;
  const rawData = dict.objectForKey(key);
  if (isObjCNil(rawData)) return null;
  const nsStr = $.NSString.alloc.initWithDataEncoding(rawData, $.NSUTF8StringEncoding);
  if (isObjCNil(nsStr)) return null;
  const text = ObjC.unwrap(nsStr);
  if (typeof text !== 'string' || text.trim().length === 0) return null;
  const parsed = JSON.parse(text);
  return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
}

function run(argv) {
  const plistPath = argv[0];
  const configKey = argv[1];
  const requestedGrace = parseInt(argv[2], 10);
  const requestedLaunchMode = argv[3] || '';
  const replaceSSIDs = argv[4] === '1';
  const legacyPlistPath = argv[5];
  const requestedSSIDs = argv.slice(6);

  let cfg = {};
  try {
    const dict = $.NSDictionary.dictionaryWithContentsOfFile(plistPath);
    let existing = readConfig(dict, configKey);
    const migrated = !isObjCNil(dict)
      && !isObjCNil(dict.objectForKey('dieuthyno.migration.didMigrateFromOrvios.v1'));
    if (!existing && !migrated) {
      existing = readConfig(
        $.NSDictionary.dictionaryWithContentsOfFile(legacyPlistPath),
        'orvios.utility.deskflow.configuration'
      );
    }
    if (existing) cfg = existing;
  } catch (e) {
    cfg = {};
  }

  cfg.isEnabled = true;

  if (requestedLaunchMode === 'app' || requestedLaunchMode === 'headlessCore') {
    cfg.launchMode = requestedLaunchMode;
  } else if (cfg.launchMode !== 'app' && cfg.launchMode !== 'headlessCore') {
    cfg.launchMode = 'app';
  }

  if (cfg.menuBarLabelStyle !== 'compactStatus' && cfg.menuBarLabelStyle !== 'iconOnly') {
    cfg.menuBarLabelStyle = 'compactStatus';
  }

  cfg.autoConnectEnabled = true;
  if (!isNaN(requestedGrace)) {
    cfg.disconnectGracePeriodMinutes = Math.min(60, Math.max(1, requestedGrace));
  } else if (typeof cfg.disconnectGracePeriodMinutes !== 'number') {
    cfg.disconnectGracePeriodMinutes = 5;
  }

  const existingSSIDs = (!replaceSSIDs && Array.isArray(cfg.trustedWiFiSSIDs))
    ? cfg.trustedWiFiSSIDs
    : [];
  cfg.trustedWiFiSSIDs = normalizeSSIDList(existingSSIDs.concat(requestedSSIDs));

  return JSON.stringify(cfg);
}
JXA
)"

if [[ -z "$UPDATED_JSON" ]]; then
  echo "Error: failed to construct DeskflowConfiguration JSON." >&2
  exit 1
fi

HEX_PAYLOAD="$(printf '%s' "$UPDATED_JSON" | od -An -tx1 | tr -d ' \n')"
defaults write "$BUNDLE_ID" "$CONFIG_KEY" -data "$HEX_PAYLOAD"

# Verify read-back from cfprefsd
VERIFY_PLIST="${TMP_DIR}/dieuthyno-defaults-verify.plist"
defaults export "$BUNDLE_ID" "$VERIFY_PLIST" >/dev/null 2>&1
VERIFY_SUMMARY="$(osascript -l JavaScript - "$VERIFY_PLIST" "$CONFIG_KEY" <<'JXA'
ObjC.import('Foundation');
function isObjCNil(obj) {
  return obj === null || obj === undefined || (typeof obj.isNil === 'function' && obj.isNil());
}
function run(argv) {
  const dict = $.NSDictionary.dictionaryWithContentsOfFile(argv[0]);
  if (isObjCNil(dict)) throw new Error('Failed to read exported defaults plist.');
  const rawData = dict.objectForKey(argv[1]);
  if (isObjCNil(rawData)) throw new Error('Deskflow configuration key not found after write.');
  const nsStr = $.NSString.alloc.initWithDataEncoding(rawData, $.NSUTF8StringEncoding);
  if (isObjCNil(nsStr)) throw new Error('Stored Deskflow configuration is not UTF-8 JSON.');
  const cfg = JSON.parse(ObjC.unwrap(nsStr));
  const ssids = Array.isArray(cfg.trustedWiFiSSIDs) ? cfg.trustedWiFiSSIDs.join(', ') : '(none)';
  return [
    '    Enabled:         ' + cfg.isEnabled,
    '    Auto-Connect:    ' + cfg.autoConnectEnabled,
    '    Launch Mode:     ' + cfg.launchMode,
    '    Trusted Wi-Fi:   ' + ssids,
    '    Quit Grace Time: ' + cfg.disconnectGracePeriodMinutes + ' min'
  ].join('\n');
}
JXA
)"
printf '%s\n' "$VERIFY_SUMMARY"

# 5. Configure Deskflow itself (Deskflow.conf + LaunchAgents)
if (( CONFIGURE_DESKFLOW == 1 )); then
  echo "==> Checking Deskflow auto-start & local configuration..."

  # Disable any user Deskflow LaunchAgents so macOS does not launch Deskflow outside trusted Wi-Fi
  FOUND_AGENTS=0
  while IFS= read -r -d '' agent_plist; do
    FOUND_AGENTS=1
    echo "    Disabling LaunchAgent: ${agent_plist}"
    launchctl bootout "gui/$(id -u)" "$agent_plist" >/dev/null 2>&1 \
      || launchctl unload "$agent_plist" >/dev/null 2>&1 \
      || true
    mv "$agent_plist" "${agent_plist}.disabled"
  done < <(find "${HOME}/Library/LaunchAgents" -maxdepth 1 -type f -iname '*deskflow*.plist' -print0 2>/dev/null)

  if (( FOUND_AGENTS == 0 )); then
    echo "    No user Deskflow LaunchAgents found."
  fi

  # Update Deskflow.conf so Deskflow.app auto-starts its core and hides to the menu bar on launch
  CONF_PATH=""
  for candidate in \
    "${HOME}/Library/Deskflow/Deskflow.conf" \
    "${HOME}/Library/Application Support/Deskflow/Deskflow.conf"; do
    if [[ -f "$candidate" ]]; then
      CONF_PATH="$candidate"
      break
    fi
  done

  if [[ -n "$CONF_PATH" ]]; then
    stop_process_gracefully "Deskflow"
    update_deskflow_conf "$CONF_PATH"
  else
    echo "    No Deskflow.conf found yet (~/Library/Deskflow/Deskflow.conf)."
    echo "    Open Deskflow once to pair/configure it, and enable 'Start core on launch'."
  fi
fi

# 6. Launch dieuthyno
if [[ -d "$APP_DEST" ]]; then
  echo "==> Launching ${APP_DEST}..."
  open -a "$APP_DEST"
fi

if (( OPEN_LOCATION_SETTINGS == 1 )); then
  open "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices" >/dev/null 2>&1 || true
fi

cat <<'EOF'

========================================================================
Setup complete! One-time macOS permissions (cannot be scripted by macOS):
========================================================================
1. Grant Location Services to dieuthyno (required on macOS 14+ to read Wi-Fi SSID):
     Click the dieuthyno menu bar icon -> Settings -> Deskflow -> Network Auto-Connect
     -> click "Allow Location Access" and approve the macOS prompt.
     (dieuthyno never tracks your location; this only unlocks the Wi-Fi name.)

2. Keep dieuthyno running at login & Deskflow off at login:
     - In dieuthyno -> Settings -> General: turn ON "Launch at Login".
     - In System Settings -> General -> Login Items: make sure Deskflow is OFF.
EOF

if (( APP_SUPPORTS_AUTOCONNECT == 0 )); then
  cat <<'EOF'

NOTE: Your installed /Applications/dieuthyno.app does not appear to have the
Network Auto-Connect build yet. Build from this branch (--build) or push and
re-run with --from-release once GitHub Actions publishes the new build.
EOF
fi
