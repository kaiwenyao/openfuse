#!/bin/bash
# OpenFuse for iPhone / iPad — build, install over USB, and renew.
#
#   Scripts/install-openfuse-ios.sh                 # pick the only/first connected iPhone or iPad
#   Scripts/install-openfuse-ios.sh --device "Kai's iPad" --team ABCDE12345
#   Scripts/install-openfuse-ios.sh --list
#
# Uses a free Apple Account (Personal Team) through Xcode automatic signing:
# the development profile expires after 7 days, so re-run the same command to
# overwrite the app and renew it. App data and Keychain items survive the
# overwrite because the bundle identifier and team stay the same.
set -euo pipefail
cd "$(dirname "$0")/.."

DEFAULT_BUNDLE_ID="com.openfuse.mobile"
BUNDLE_ID="${OPENFUSE_BUNDLE_ID:-$DEFAULT_BUNDLE_ID}"
CONFIG="Release"
DERIVED="build/mobile-device"
DEVICE_ARG=""
TEAM_ARG=""
TEAM="${OPENFUSE_DEVELOPMENT_TEAM:-}"
LAUNCH=1
LIST_ONLY=0

usage() {
  sed -n '2,10p' "$0"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --device) DEVICE_ARG="${2:-}"; shift 2 ;;
    --team) TEAM_ARG="${2:-}"; shift 2 ;;
    --bundle-id) BUNDLE_ID="${2:-}"; shift 2 ;;
    --configuration) CONFIG="${2:-}"; shift 2 ;;
    --derived) DERIVED="${2:-}"; shift 2 ;;
    --no-launch) LAUNCH=0; shift ;;
    --list) LIST_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

fail() { echo "error: $*" >&2; exit 1; }

# --- prerequisites --------------------------------------------------------

xcode-select -p >/dev/null 2>&1 || fail "Xcode 未安装或未选中：先安装 Xcode，再运行 sudo xcode-select -s /Applications/Xcode.app"
command -v xcodebuild >/dev/null 2>&1 || fail "找不到 xcodebuild"
command -v xcrun >/dev/null 2>&1 || fail "找不到 xcrun"
command -v openssl >/dev/null 2>&1 || fail "找不到 openssl"
command -v python3 >/dev/null 2>&1 || fail "找不到 python3（请确认已安装 Xcode Command Line Tools）"
xcrun devicectl --version >/dev/null 2>&1 || fail "devicectl 不可用：需要 Xcode 15 及以上"
if ! command -v xcodegen >/dev/null 2>&1; then
  fail "缺少 XcodeGen：brew install xcodegen"
fi

# --- connected iPhone / iPad ---------------------------------------------

DEVICES_RAW=$(mktemp "${TMPDIR:-/tmp}/openfuse-devices.XXXXXX")
DEVICES_JSON="$DEVICES_RAW.json"
trap 'rm -f "$DEVICES_RAW" "$DEVICES_RAW.ios" "$DEVICES_RAW.offline" "$DEVICES_JSON"' EXIT
xcrun xctrace list devices >"$DEVICES_RAW" 2>/dev/null || true

# Real online devices live in the "== Devices ==" section; keep iPhone/iPad only.
awk '
  /^== .* ==/ {section=($0=="== Devices ==")?"devices":"other"; next}
  section=="devices" && ($0 ~ /iPhone/ || $0 ~ /iPad/) {print}
' "$DEVICES_RAW" > "$DEVICES_RAW.ios"
awk '
  /^== .* ==/ {section=($0=="== Devices Offline ==")?"offline":"other"; next}
  section=="offline" && ($0 ~ /iPhone/ || $0 ~ /iPad/) {print}
' "$DEVICES_RAW" > "$DEVICES_RAW.offline"

# Fallback to devicectl when xctrace sees no phones; exclude simulators, watches, etc.
if ! grep -q . "$DEVICES_RAW.ios" 2>/dev/null; then
  if xcrun devicectl list devices --json-output "$DEVICES_JSON" >/dev/null 2>&1; then
    python3 - "$DEVICES_JSON" >> "$DEVICES_RAW.ios" <<'PY'
import json, re, sys
try:
    with open(sys.argv[1]) as f:
        data = json.load(f)
except Exception:
    sys.exit(0)
for dev in (data.get("result") or {}).get("devices") or []:
    hw = dev.get("hardwareProperties") or (dev.get("properties") or {}).get("hardware") or {}
    pt = hw.get("productType") or ""
    if hw.get("deviceType") not in ("iPhone", "iPad") and not re.match(r"^(iPhone|iPad)\d+,\d+$", pt):
        continue
    if not re.match(r"^(iPhone|iPad)\d+,\d+$", pt):
        continue
    if hw.get("reality") == "simulated" or hw.get("fidelity") == "simulated" or dev.get("visibilityClass") == "simulators":
        continue
    dp = dev.get("deviceProperties") or {}
    name = dp.get("name") or hw.get("marketingName") or "iPhone"
    ver = dp.get("osVersion") or dp.get("version") or ""
    udid = hw.get("udid") or dev.get("identifier") or ""
    if not udid:
        continue
    print(f"{name} ({ver}) ({udid})" if ver else f"{name} ({udid})")
PY
  fi
fi

# bash 3.2 (system bash) has no mapfile: keep the list in a file and index it.
IOS_COUNT=$(grep -c . "$DEVICES_RAW.ios" 2>/dev/null || true)
[ -n "$IOS_COUNT" ] || IOS_COUNT=0
ios_line() { sed -n "${1}p" "$DEVICES_RAW.ios"; }
print_usb_guidance() {
  echo "USB 连接准备步骤（每台设备一次）："
  echo "  1. 用数据线（非纯充电线）连接 iPhone/iPad 与 Mac，解锁设备并点「信任此电脑」，输入锁屏密码。"
  echo "  2. 设置 → 隐私与安全性 → 开发者模式 → 打开，然后按提示重启设备。"
  echo "  3. Xcode → Settings… → Accounts 登录免费 Apple 账户并添加 Apple Development 证书。"
  echo "  4. 首次安装后在 设置 → 通用 → VPN与设备管理 中信任你的开发者证书。"
  echo "排查命令：xcrun devicectl list devices"
}
if [ "$IOS_COUNT" -eq 0 ]; then
  echo "没有检测到已连接的 iPhone / iPad。"
  if grep -q . "$DEVICES_RAW.offline" 2>/dev/null; then
    echo "注意：以下设备当前离线，请解锁设备、插紧数据线并在设备上信任这台 Mac："
    sed 's/^/  /' "$DEVICES_RAW.offline"
  fi
  echo
  print_usb_guidance
  echo
  echo "插好并解锁设备后重新运行：bash Scripts/install-openfuse-ios.sh"
  [ "$LIST_ONLY" = "1" ] && exit 0
  exit 3
fi

print_device() {
  local i="$1" line
  line=$(ios_line "$i")
  local name udid os
  name=$(printf '%s' "$line" | sed -E 's/ \([0-9A-Fa-f-]{8,}\)$//' | sed -E 's/ \([0-9.]+\)$//')
  udid=$(printf '%s' "$line" | sed -nE 's/.*\(([0-9A-Fa-f-]{8,})\)$/\1/p')
  os=$(printf '%s' "$line" | sed -nE 's/.*\(([0-9]+\.[0-9.]+)\) \(([0-9A-Fa-f-]{8,})\)$/\1/p')
  printf '  %d) %s%s\n     UDID: %s\n' "$i" "$name" "${os:+ · iOS $os}" "$udid"
}

if [ "$LIST_ONLY" = "1" ]; then
  echo "已连接的 iPhone / iPad："
  i=1
  while [ "$i" -le "$IOS_COUNT" ]; do print_device "$i"; i=$((i + 1)); done
  exit 0
fi

SELECTED_LINE=""
if [ -n "$DEVICE_ARG" ]; then
  i=1
  while [ "$i" -le "$IOS_COUNT" ]; do
    line=$(ios_line "$i")
    if printf '%s' "$line" | grep -qiF "$DEVICE_ARG"; then SELECTED_LINE="$line"; break; fi
    i=$((i + 1))
  done
  if [ -z "$SELECTED_LINE" ]; then
    echo "error: 没有找到在线设备“${DEVICE_ARG}”。" >&2
    if printf '%s' "$DEVICE_ARG" | grep -q . && grep -qiF "$DEVICE_ARG" "$DEVICES_RAW.offline" 2>/dev/null; then
      echo "warning: 该设备当前在 xctrace 中显示离线，请解锁屏幕、插紧数据线并在设备上信任这台 Mac。" >&2
    fi
    echo "请先解锁设备并信任此电脑，再用 --list 查看已连接设备。" >&2
    exit 3
  fi
elif [ "$IOS_COUNT" -eq 1 ]; then
  SELECTED_LINE=$(ios_line 1)
else
  echo "检测到多台设备，请选择要安装的一台："
  i=1
  while [ "$i" -le "$IOS_COUNT" ]; do print_device "$i"; i=$((i + 1)); done
  printf '输入序号：'
  read -r choice
  case "$choice" in
    ''|*[!0-9]*) fail "无效的序号" ;;
  esac
  [ "$choice" -ge 1 ] && [ "$choice" -le "$IOS_COUNT" ] || fail "序号超出范围"
  SELECTED_LINE=$(ios_line "$choice")
fi

UDID=$(printf '%s' "$SELECTED_LINE" | sed -nE 's/.*\(([0-9A-Fa-f-]{8,})\)$/\1/p')
DEVICE_NAME=$(printf '%s' "$SELECTED_LINE" | sed -E 's/ \([0-9A-Fa-f-]{8,}\)$//' | sed -E 's/ \([0-9.]+\)$//')
[ -n "$UDID" ] || fail "无法解析设备 UDID：$SELECTED_LINE"
if grep -qF "$UDID" "$DEVICES_RAW.offline" 2>/dev/null; then
  echo "warning: 设备 $DEVICE_NAME 在 xctrace 中显示离线；请解锁屏幕、插紧 USB 数据线并点「信任此电脑」。" >&2
fi

# --- signing identity / team ---------------------------------------------

if [ -n "$TEAM_ARG" ]; then
  TEAM="$TEAM_ARG"
elif [ -z "$TEAM" ]; then
  # The value in parentheses in the certificate common name is the certificate
  # identifier, not the Team ID. The team is the certificate's OU.
  TEAM=$(security find-certificate -c "Apple Development" -p 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null \
    | grep -oE 'OU[[:space:]]*=[[:space:]]*[A-Z0-9]{10}' | head -1 \
    | sed -E 's/.*=[[:space:]]*//')
fi
if [ -z "$TEAM" ]; then
  # Fall back to the first teamID Xcode stored in its Accounts preferences.
  TEAM=$(python3 - <<'PY'
import os, plistlib
path = os.path.expanduser("~/Library/Preferences/com.apple.dt.Xcode.plist")
try:
    with open(path, "rb") as f:
        data = plistlib.load(f)
except Exception:
    data = {}
for teams in (data.get("IDEProvisioningTeamByIdentifier") or {}).values():
    for team in teams or []:
        tid = (team or {}).get("teamID")
        if tid:
            print(tid)
            raise SystemExit(0)
PY
)
fi
if ! [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
  cat >&2 <<MSG
error: 无法确定有效的 10 位 Team ID（当前解析值：“${TEAM:-空}”）。

请按以下顺序处理：
  1. 优先手动指定：bash Scripts/install-openfuse-ios.sh --team 你的10位TeamID
  2. 若尚未生成 Apple Development 证书：Xcode → Settings… → Accounts → “+” 登录免费 Apple 账户，
     选中 Personal Team → “Manage Certificates…” → “+” → Apple Development。
  3. 自查证书 OU（括号里的 V37H5H6Z76 之类是证书编号，不是 Team ID，真正 Team ID 是 OU）：
     security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject
MSG
  exit 4
fi

echo "设备：$DEVICE_NAME ($UDID)"
echo "团队：$TEAM"
echo "Bundle ID：$BUNDLE_ID"

# --- build ----------------------------------------------------------------

echo "[1/3] 构建（自动签名，免费 Personal Team）…"
BUILD_LOG=$(mktemp "${TMPDIR:-/tmp}/openfuse-ios-build.XXXXXX")
trap 'rm -f "$DEVICES_RAW" "$DEVICES_RAW.ios" "$DEVICES_RAW.offline" "$DEVICES_JSON" "$BUILD_LOG"' EXIT
if ! Scripts/build-ios.sh --device --team "$TEAM" --derived "$DERIVED" --configuration "$CONFIG" --bundle-id "$BUNDLE_ID" >"$BUILD_LOG" 2>&1; then
  echo "error: iPhone 构建失败。关键报错：" >&2
  grep -E 'error:' "$BUILD_LOG" | head -30 >&2 || true
  echo "完整日志末尾：" >&2
  tail -30 "$BUILD_LOG" >&2
  echo "完整构建日志保留在：${BUILD_LOG}（重跑前不会自动删除时请复制）" >&2
  trap 'rm -f "$DEVICES_RAW" "$DEVICES_RAW.ios" "$DEVICES_RAW.offline" "$DEVICES_JSON"' EXIT
  exit 6
fi
rm -f "$BUILD_LOG"

APP="$DERIVED/Build/Products/${CONFIG}-iphoneos/OpenFuse.app"
[ -d "$APP" ] || fail "没有找到构建产物：$APP"

PROFILE="$APP/embedded.mobileprovision"
EXPIRY=""
if [ -f "$PROFILE" ]; then
  PXML=$(mktemp "${TMPDIR:-/tmp}/openfuse-profile.XXXXXX")
  if security cms -D -i "$PROFILE" >"$PXML" 2>/dev/null; then
    EXPIRY=$(plutil -extract ExpirationDate raw -o - "$PXML" 2>/dev/null || true)
  fi
  rm -f "$PXML"
fi

echo "[2/3] 通过 USB 安装（覆盖旧版本，保留 App 数据与 Keychain）…"
if ! xcrun devicectl device install app --device "$UDID" "$APP"; then
  cat >&2 <<'MSG'
error: 安装失败。常见原因：
  - 设备未解锁，或还没点“信任此电脑”；
  - 设置 → 隐私与安全性 → 开发者模式 没打开（打开后需重启设备）；
  - 该 Apple ID 的免费开发证书数量已满：Xcode → Settings → Accounts → Manage Certificates 删除旧证书后重试；
  - Bundle ID 已被别的团队占用：用 --bundle-id com.openfuse.mobile.<你的名字> 换一个。
MSG
  exit 5
fi

echo "安装成功：OpenFuse 已写入 ${DEVICE_NAME}。"
if [ "$LAUNCH" = "1" ]; then
  echo "[3/3] 启动 OpenFuse…"
  LAUNCH_ERR=$(xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID" 2>&1 || true)
  if [ -z "$LAUNCH_ERR" ] || printf '%s' "$LAUNCH_ERR" | grep -q 'Launched application with'; then
    echo "OpenFuse 已在手机上启动。"
  else
    echo "自动启动暂未放行：首次自签安装需要先在手机上信任开发者证书。"
    echo "请在 iPhone 上打开：设置 → 通用 → VPN 与设备管理 → 点你的 Apple ID（Apple Development）→ 点「信任」。"
    echo "信任后直接点桌面上的 OpenFuse 图标即可，无需重新安装。"
  fi
else
  echo "[3/3] 已跳过启动（--no-launch）。"
fi

echo
if [ -n "$EXPIRY" ]; then
  DAYS=$(python3 - "$EXPIRY" <<'PY'
import datetime, sys
raw = sys.argv[1].strip()
for fmt in ("%Y-%m-%dT%H:%M:%SZ", "%Y-%m-%d %H:%M:%S +0000"):
    try:
        dt = datetime.datetime.strptime(raw, fmt).replace(tzinfo=datetime.timezone.utc)
        break
    except ValueError:
        dt = None
if dt is None:
    print("")
else:
    delta = dt - datetime.datetime.now(datetime.timezone.utc)
    print(max(0, int(delta.total_seconds() // 86400)))
PY
)
  echo "描述文件到期：${EXPIRY}（约 ${DAYS:-?} 天）"
else
  echo "未能读取描述文件到期日；免费 Personal Team 的签名 7 天到期。"
fi
RENEW_CMD="bash Scripts/install-openfuse-ios.sh --device \"$DEVICE_NAME\""
if [ -n "$TEAM_ARG" ]; then
  RENEW_CMD="$RENEW_CMD --team \"$TEAM_ARG\""
fi
if [ "$BUNDLE_ID" != "$DEFAULT_BUNDLE_ID" ]; then
  RENEW_CMD="$RENEW_CMD --bundle-id \"$BUNDLE_ID\""
fi
echo "免费 Personal Team 的签名 7 天到期；到期前插线运行以下命令即可覆盖续签（保留 App 数据与 Keychain）："
echo "  $RENEW_CMD"
