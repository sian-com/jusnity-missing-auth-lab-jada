#!/usr/bin/env bash
set -euo pipefail

# 送り先は 127.0.0.1 だけ（このリポジトリの docker compose で起動したローカルのラボ）
cd "$(dirname "$0")/.."

GATE_PORT="${LAB_GATE_PORT:-18180}"
DIRECT_PORT="${LAB_DIRECT_PORT:-18181}"

# ポートは 1〜65535 の整数だけを受け付ける（URL に別の送り先が紛れ込まないようにする）
for pair in "LAB_GATE_PORT:${GATE_PORT}" "LAB_DIRECT_PORT:${DIRECT_PORT}"; do
  name="${pair%%:*}"
  value="${pair#*:}"
  case "$value" in
    ''|*[!0-9]*)
      echo "ERROR: ${name} must be an integer between 1 and 65535 (got: ${value})" >&2
      exit 1
      ;;
  esac
  if [ "${#value}" -gt 5 ] || [ "$((10#$value))" -lt 1 ] || [ "$((10#$value))" -gt 65535 ]; then
    echo "ERROR: ${name} must be an integer between 1 and 65535 (got: ${value})" >&2
    exit 1
  fi
done
if [ "$GATE_PORT" = "$DIRECT_PORT" ]; then
  echo "ERROR: LAB_GATE_PORT and LAB_DIRECT_PORT must be different (both are ${GATE_PORT})" >&2
  exit 1
fi

GATE="http://127.0.0.1:${GATE_PORT}"
DIRECT="http://127.0.0.1:${DIRECT_PORT}"
LOGIN_JSON='{"login_id":"demo_staff","password":"lab-demo-pass-0001"}'

# -q：利用者の curl 設定ファイルを読まない。--noproxy：プロキシの環境変数があっても 127.0.0.1 へ直接つなぐ。
# 応答が止まっても待ち続けないよう、1回の通信は最大20秒で打ち切る
CURL=(curl -q -sS --noproxy '*' --connect-timeout 3 --max-time 20)

TMP_BODY="$(mktemp)"
TMP_JAR="$(mktemp)"
trap 'rm -f "$TMP_BODY" "$TMP_JAR"' EXIT

echo "=== [0] Target and readiness check (${GATE}/ready) ==="
# 相手の取り違えを防ぐ：このリポジトリの Compose プロジェクトの gate が、指定のポートを出していることを先に確かめる。
# 同じポートに別のサービスがいても、そちらへはリクエストを送らない
GATE_BIND="$(docker compose port gate 80 2>/dev/null || true)"
if [ -z "$GATE_BIND" ]; then
  echo "ERROR: the gate container of this Compose project is not running. Run 'docker compose up -d --build' in this repository first." >&2
  exit 1
fi
if [ "${GATE_BIND##*:}" != "$GATE_PORT" ]; then
  echo "ERROR: this project's gate is published on ${GATE_BIND}, not on port ${GATE_PORT}. Pass the same LAB_GATE_PORT that you used for 'docker compose up'." >&2
  exit 1
fi
echo "TARGET: this project's gate container is published on ${GATE_BIND}"

READY_OK=0
DEADLINE=$((SECONDS + 30))
while [ "$SECONDS" -lt "$DEADLINE" ]; do
  CODE="$(curl -q -s --noproxy '*' --connect-timeout 2 --max-time 2 -o "$TMP_BODY" -w '%{http_code}' "${GATE}/ready" || true)"
  if [ "$CODE" = "200" ]; then
    READY_OK=1
    break
  fi
  sleep 1
done
if [ "$READY_OK" != "1" ]; then
  echo "ERROR: API/DB readiness check failed on port ${GATE_PORT} (waited about 30 seconds). See 'docker compose logs'." >&2
  exit 1
fi
# 応答がこのラボのものかを中身でも確かめる（status と mode）
READY_MODE="$(python3 - "$TMP_BODY" <<'PY'
import json, sys
try:
    data = json.loads(open(sys.argv[1], encoding="utf-8").read())
except Exception:
    data = None
if not isinstance(data, dict) or data.get("status") != "ready" or data.get("mode") not in ("vulnerable", "fixed"):
    sys.exit(1)
print(data["mode"])
PY
)" || {
  echo "ERROR: ${GATE}/ready did not return this lab's ready response" >&2
  exit 1
}
echo "READY: HTTP 200 (mode=${READY_MODE})"
echo ""

# curl の引数をそのまま受けて HTTP 状態を返す。本文は $TMP_BODY に入る。
# 通信に失敗したとき（接続できない・途中で切れた・時間切れ）は curl-exit-<終了コード> を返し、検査は不一致で止まる
http() {
  : > "$TMP_BODY"
  local code rc=0
  code="$("${CURL[@]}" -o "$TMP_BODY" -w '%{http_code}' "$@")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "curl-exit-${rc}"
  else
    echo "$code"
  fi
}

# 直前の応答（$TMP_BODY）を表示し、HTTP 状態と中身を確かめる。1件でも違えば終了コード 1
check() {
  local label="$1"
  local got_code="$2"
  local expected_code="$3"
  local mode="$4"

  echo "=== ${label} ==="
  python3 - "$TMP_BODY" <<'PY'
import sys
body = open(sys.argv[1], encoding="utf-8", errors="replace").read()
print(body if len(body) <= 600 else body[:600] + f" ...（全{len(body)}文字。以下略）")
PY
  echo "HTTP_STATUS:${got_code}"
  if [ "$got_code" != "$expected_code" ]; then
    echo "ASSERTION FAILED (${label}): expected HTTP ${expected_code}, got ${got_code}" >&2
    exit 1
  fi
  # 判定は if と sys.exit(1) で書く（assert は python の最適化の設定で消えるので使わない）
  python3 - "$TMP_BODY" "$mode" "$label" <<'PY'
import json, sys

mode, label = sys.argv[2], sys.argv[3]


def fail(msg):
    print(f"ASSERTION FAILED ({label}): {msg}", file=sys.stderr)
    sys.exit(1)


def need(cond, msg):
    if not cond:
        fail(msg)


try:
    data = json.loads(open(sys.argv[1], encoding="utf-8").read())
except Exception as e:
    fail(f"response body is not JSON: {type(e).__name__}")

TWELVE = {
    "full_name", "kana_name", "birth_date", "postal_code", "address", "shipping_address",
    "phone", "email", "lab_cert_no", "route_note", "remarks", "role_type",
}


def items_of(obj, n):
    """{"count": n, "items": [n 件の dict]} の形であることを確かめて items を返す"""
    need(isinstance(obj, dict), f"expected an object, got {type(obj).__name__}")
    items = obj.get("items")
    need(obj.get("count") == n and isinstance(items, list) and len(items) == n,
         f"expected {n} items, got count={obj.get('count')!r}")
    need(all(isinstance(i, dict) for i in items), "items must be objects")
    return items


if mode == "login_required":
    need(data == {"error": "login_required", "message": "ログインが必要です"}, f"unexpected body: {data!r}")
elif mode == "logged_in":
    need(data == {"status": "logged_in", "login_id": "demo_staff"}, f"unexpected body: {data!r}")
elif mode == "member_list_10":
    items = items_of(data, 10)
    need(set(items[0]) == {"id", "full_name", "role_type"}, f"unexpected keys: {sorted(items[0])}")
elif mode == "registry_dump":
    need(isinstance(data, dict), "expected an object")
    members = items_of(data.get("members"), 10)
    partners = items_of(data.get("partners"), 5)
    for item in members:
        need(TWELVE <= set(item), f"12 fields expected, got: {sorted(item)}")
    need(members[0].get("full_name") == "山田 太郎", f"unexpected first member: {members[0]!r}")
    need(members[0].get("email") == "taro.yamada@example.com", f"unexpected first member: {members[0]!r}")
    need(partners[0].get("partner_name") == "架空商事A株式会社", f"unexpected first partner: {partners[0]!r}")
    print("CHECK: 登録されている人 10件（12項目）と取引先 5件を、ログインなしで取得できた")
elif mode == "labels_10":
    items = items_of(data, 10)
    need(items[0].get("full_name") == "山田 太郎", f"unexpected first item: {items[0]!r}")
    need(items[0].get("shipping_address") == "東京都サンプル区1-1-1", f"unexpected first item: {items[0]!r}")
    print("CHECK: 氏名・郵便番号・送付先住所 10件を、ログインなしで取得できた")
else:
    fail(f"unknown mode: {mode}")
PY
  echo ""
}

CODE="$(http "${GATE}/api/v1/members")"
check "[1] 入口(:${GATE_PORT}) ログインなしで一覧 /api/v1/members -> 401（この機能にはログインの確認がある）" "$CODE" "401" "login_required"

CODE="$(http -c "$TMP_JAR" -H 'Content-Type: application/json' -d "$LOGIN_JSON" "${GATE}/api/v1/login")"
check "[2a] 入口(:${GATE_PORT}) 見本アカウントでログイン -> 200" "$CODE" "200" "logged_in"

CODE="$(http -b "$TMP_JAR" "${GATE}/api/v1/members")"
check "[2b] 入口(:${GATE_PORT}) ログイン後に一覧 /api/v1/members -> 200（正常な利用）" "$CODE" "200" "member_list_10"

# ここから下は、[2a] で受け取ったセッションのクッキーを送らない（ログインしていないリクエスト）
CODE="$(http "${GATE}/api/v1/registry/export")"
check "[3] 入口(:${GATE_PORT}) ログインなしで一括出力 /api/v1/registry/export -> 200で登録情報を取得できてしまう" "$CODE" "200" "registry_dump"

CODE="$(http "${GATE}/api/v1/reports/shipping-labels")"
check "[4] 入口(:${GATE_PORT}) ログインなしで帳票出力 /api/v1/reports/shipping-labels -> 200（同種の付け忘れ）" "$CODE" "200" "labels_10"

# 直通口も、このプロジェクトの api が出しているポートであることを確かめてから叩く
DIRECT_BIND="$(docker compose port api 8000 2>/dev/null || true)"
if [ -z "$DIRECT_BIND" ] || [ "${DIRECT_BIND##*:}" != "$DIRECT_PORT" ]; then
  echo "ASSERTION FAILED ([5] 直通口): this project's api does not publish port ${DIRECT_PORT} on the host (docker compose port api 8000 -> '${DIRECT_BIND:-none}'). No request was sent to port ${DIRECT_PORT}." >&2
  exit 1
fi
CODE="$(http "${DIRECT}/api/v1/registry/export")"
check "[5] 直通口(:${DIRECT_PORT}) 入口を通らずにログインなしで一括出力 -> 200（入口の経路の絞り込みと記録を通らない）" "$CODE" "200" "registry_dump"

echo "ALL REPRODUCTION CHECKS PASSED"
