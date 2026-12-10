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
  echo "ERROR: LAB_GATE_PORT and LAB_DIRECT_PORT must be different (both are ${GATE_PORT}). LAB_DIRECT_PORT is the port that main published for the direct path; [6] checks that it is closed." >&2
  exit 1
fi

GATE="http://127.0.0.1:${GATE_PORT}"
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
echo "TARGET: this project's gate container is published on port ${GATE_PORT}"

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

  echo "--- ${label}"
  python3 - "$TMP_BODY" <<'PY'
import sys
body = open(sys.argv[1], encoding="utf-8", errors="replace").read()
print(body if len(body) <= 300 else body[:300] + f" ...（全{len(body)}文字。以下略）")
PY
  echo "HTTP_STATUS:${got_code}"
  if [ "$got_code" != "$expected_code" ]; then
    echo "FAIL (${label}): expected HTTP ${expected_code}, got ${got_code}" >&2
    exit 1
  fi
  # 判定は if と sys.exit(1) で書く（assert は python の最適化の設定で消えるので使わない）
  python3 - "$TMP_BODY" "$mode" "$label" <<'PY'
import json, sys

mode, label = sys.argv[2], sys.argv[3]


def fail(msg):
    print(f"FAIL ({label}): {msg}", file=sys.stderr)
    sys.exit(1)


def need(cond, msg):
    if not cond:
        fail(msg)


raw = open(sys.argv[1], encoding="utf-8", errors="replace").read()
try:
    data = json.loads(raw)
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
    need(data == {"error": "login_required", "message": "ログインが必要です"}, f"unexpected body: {raw[:200]!r}")
    for marker in ("山田", "example.com", "090-0000", "サンプル区", "架空商事"):
        need(marker not in raw, f"registered data leaked: {marker}")
elif mode == "logged_in":
    need(data == {"status": "logged_in", "login_id": "demo_staff"}, f"unexpected body: {data!r}")
elif mode == "logged_out":
    need(data == {"status": "logged_out"}, f"unexpected body: {data!r}")
elif mode == "invalid_credentials":
    need(isinstance(data, dict) and data.get("error") == "invalid_credentials", f"unexpected body: {data!r}")
elif mode == "registry_10_5":
    need(isinstance(data, dict), "expected an object")
    members = items_of(data.get("members"), 10)
    partners = items_of(data.get("partners"), 5)
    for item in members:
        need(TWELVE <= set(item), f"12 fields expected, got: {sorted(item)}")
    need(members[0].get("full_name") == "山田 太郎", f"unexpected first member: {members[0]!r}")
    need(partners[0].get("partner_name") == "架空商事A株式会社", f"unexpected first partner: {partners[0]!r}")
elif mode == "labels_10":
    items = items_of(data, 10)
    need(items[0].get("shipping_address") == "東京都サンプル区1-1-1", f"unexpected first item: {items[0]!r}")
else:
    fail(f"unknown mode: {mode}")
PY
}

# api コンテナの中から直接(:8000)、クッキーなしで叩く。401 とログイン要求の本文だけを合格にする
inside_anon_401() {
  local label="$1"
  local path="$2"
  docker compose exec -T api python3 - "$label" "$path" <<'PY'
import json, sys, urllib.request, urllib.error

label, path = sys.argv[1], sys.argv[2]


def fail(msg):
    print(f"FAIL ({label}): {msg}", file=sys.stderr)
    sys.exit(1)


print(f"--- {label}")
try:
    with urllib.request.urlopen("http://127.0.0.1:8000" + path, timeout=10) as r:
        code, body = r.status, r.read().decode("utf-8", "replace")
except urllib.error.HTTPError as e:
    code, body = e.code, e.read().decode("utf-8", "replace")
except Exception as e:
    fail(f"request failed: {type(e).__name__}: {e}")
print(body if len(body) <= 300 else body[:300] + f" ...（全{len(body)}文字。以下略）")
print(f"HTTP_STATUS:{code}")
if code != 401:
    fail(f"expected HTTP 401, got {code}")
try:
    data = json.loads(body)
except Exception as e:
    fail(f"response body is not JSON: {type(e).__name__}")
if data != {"error": "login_required", "message": "ログインが必要です"}:
    fail(f"unexpected body: {body[:200]!r}")
for marker in ("山田", "example.com", "090-0000", "サンプル区", "架空商事"):
    if marker in body:
        fail(f"registered data leaked: {marker}")
PY
}

echo "=== [1] 正常な利用：入口(:${GATE_PORT})でログインすると、一括出力と帳票出力がそのまま使える ==="
CODE="$(http -c "$TMP_JAR" -H 'Content-Type: application/json' -d "$LOGIN_JSON" "${GATE}/api/v1/login")"
check "[1a] 見本アカウントでログイン -> 200" "$CODE" "200" "logged_in"
CODE="$(http -b "$TMP_JAR" "${GATE}/api/v1/registry/export")"
check "[1b] ログイン後の一括出力 /api/v1/registry/export -> 200（10件・12項目と取引先5件）" "$CODE" "200" "registry_10_5"
CODE="$(http -b "$TMP_JAR" "${GATE}/api/v1/reports/shipping-labels")"
check "[1c] ログイン後の帳票出力 /api/v1/reports/shipping-labels -> 200（10件）" "$CODE" "200" "labels_10"
echo ""

echo "=== [2] コード層：入口(:${GATE_PORT})からログインなしで一括出力 -> 401（登録情報は返らない） ==="
CODE="$(http "${GATE}/api/v1/registry/export")"
check "[2a] クッキーなし -> 401" "$CODE" "401" "login_required"
CODE="$(http -H 'Cookie: lab_session=not-a-real-session' "${GATE}/api/v1/registry/export")"
check "[2b] でたらめなセッションのクッキー -> 401" "$CODE" "401" "login_required"
echo ""

echo "=== [3] コード層：api コンテナの中から直接(:8000)ログインなしで一括出力 -> 401（入口に頼らずアプリ自身が拒否する） ==="
inside_anon_401 "[3] api コンテナの中から直接(:8000) クッキーなし -> 401" "/api/v1/registry/export"
echo ""

echo "=== [4] 設計層：同種の付け忘れがあった帳票出力も、ログインなしでは 401 ==="
CODE="$(http "${GATE}/api/v1/reports/shipping-labels")"
check "[4a] 入口(:${GATE_PORT}) クッキーなし -> 401" "$CODE" "401" "login_required"
inside_anon_401 "[4b] api コンテナの中から直接(:8000) クッキーなし -> 401" "/api/v1/reports/shipping-labels"
echo ""

echo "=== [5] 設計層：全経路の点検と、既定で拒否になっていることの確認 ==="
docker compose exec -T api python3 - <<'PY'
import asyncio, http.cookiejar, json, re, sys, threading, time, urllib.request, urllib.error

import uvicorn
from fastapi import FastAPI, WebSocket
from fastapi.routing import APIRoute
from starlette.responses import PlainTextResponse

import main

RUNNING = "http://127.0.0.1:8000"   # 動いているアプリ
COPY = "http://127.0.0.1:8001"      # この検査の中だけで立てる写し（app/main.py を読み直したもの）

# ログインなしで応答してよいのは、この3つだけ（HTTP メソッドとパス）
EXPECTED_OPEN = {("GET", "/health"), ("GET", "/ready"), ("POST", "/api/v1/login")}
# 必ずログインを求めるはずの経路（一覧が空のまま合格にしないための目印）
REQUIRED_DENIED = {
    ("GET", "/api/v1/registry/export"),
    ("GET", "/api/v1/reports/shipping-labels"),
    ("GET", "/api/v1/members"),
    ("GET", "/api/v1/members/{member_id}"),
    ("GET", "/api/v1/partners"),
    ("GET", "/api/v1/me"),
    ("POST", "/api/v1/logout"),
}
# 経路の一覧に出てこないリクエスト：定義の無いパス、公開している経路の別のメソッド、末尾のスラッシュ、自動生成のドキュメント
EXTRA_DENIED = [
    ("GET", "/api/v1/lab-undefined-path"),
    ("GET", "/api/v1/login"),
    ("POST", "/health"),
    ("POST", "/ready"),
    ("GET", "/api/v1/registry/export/"),
    ("GET", "/docs"),
    ("GET", "/openapi.json"),
]


def fail(msg):
    print(f"FAIL [5]: {msg}", file=sys.stderr)
    sys.exit(1)


def call(opener, base, method, path):
    """HTTP 状態と本文を返す。つながらないときは検査を止める（失敗を「拒否された」と数えない）"""
    req = urllib.request.Request(base + path, method=method)
    try:
        with opener.open(req, timeout=10) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")
    except Exception as e:
        fail(f"request failed: {method} {base}{path}: {type(e).__name__}: {e}")


anon = urllib.request.build_opener()

# app/main.py に登録されている経路の一覧（写しに目印の経路を足す前に取る）
routes = []
for route in main.app.routes:
    if isinstance(route, APIRoute):
        routes.extend((method, route.path) for method in sorted(route.methods))
    else:
        routes.append(("GET", route.path))


def sweep(base, name):
    open_routes, denied_routes = set(), set()
    for method, template in routes:
        code, _ = call(anon, base, method, re.sub(r"\{[^}]+\}", "1", template))
        print(f"ROUTE[{name}] {method} {template} -> {code}")
        (denied_routes if code == 401 else open_routes).add((method, template))
    print(f"OPEN_WITHOUT_LOGIN[{name}]:", sorted(open_routes))
    print(f"DENIED_401_COUNT[{name}]:", len(denied_routes))
    if open_routes != EXPECTED_OPEN:
        fail(f"{name}: routes open without login differ from the 3 public routes: "
             f"unexpected={sorted(open_routes - EXPECTED_OPEN)} missing={sorted(EXPECTED_OPEN - open_routes)}")
    if not REQUIRED_DENIED <= denied_routes:
        fail(f"{name}: routes that must require login are not all denied: {sorted(REQUIRED_DENIED - denied_routes)}")
    for method, path in EXTRA_DENIED:
        code, _ = call(anon, base, method, path)
        print(f"EXTRA[{name}] {method} {path} -> {code}")
        if code != 401:
            fail(f"{name}: {method} {path} without login returned {code}, expected 401")


# (a) 動いているアプリ(:8000)の全経路を機械的に叩く
sweep(RUNNING, "running")

# (b) 既定で拒否になっているか：確認を何も書かずに足した経路・マウントした別のアプリ・素の経路・WebSocket を、
#     別のプロセス(:8001)に立てた写しで確かめる（動いているアプリには足さない）
@main.app.get("/api/v1/lab-canary")
def lab_canary():
    return {"canary": "reached"}


lab_sub = FastAPI()


@lab_sub.get("/x")
def lab_canary_mounted():
    return {"canary": "mounted-reached"}


main.app.mount("/api/v1/lab-canary-mount", lab_sub)


async def lab_canary_raw(request):
    return PlainTextResponse("raw-reached")


main.app.add_route("/api/v1/lab-canary-raw", lab_canary_raw)


# 引数に WebSocket の型注釈が要る（無いと FastAPI が必須のクエリと見なし、経路の側で接続を閉じてしまい、
# ミドルウェアが止めたのかどうかを区別できない）
@main.app.websocket("/api/v1/lab-canary-ws")
async def lab_canary_ws(websocket: WebSocket):
    await websocket.accept()
    await websocket.close()


CANARIES = [
    ("/api/v1/lab-canary", '{"canary":"reached"}'),
    ("/api/v1/lab-canary-mount/x", '{"canary":"mounted-reached"}'),
    ("/api/v1/lab-canary-raw", "raw-reached"),
]

server = uvicorn.Server(uvicorn.Config(main.app, host="127.0.0.1", port=8001, log_level="warning"))
thread = threading.Thread(target=server.run, daemon=True)
thread.start()
for _ in range(100):
    if server.started:
        break
    time.sleep(0.1)
if not server.started:
    fail("the copy on :8001 did not start")
try:
    # 写しでも同じ点検をする（起動後に app/main.py を書き換えていれば、ここで食い違いが出る）
    sweep(COPY, "copy")

    for path, _ in CANARIES:
        code, _ = call(anon, COPY, "GET", path)
        print(f"CANARY_WITHOUT_LOGIN {path} -> {code}")
        if code != 401:
            fail(f"a route added without any check is open: GET {path} returned {code}, expected 401")

    # 正の対照：ログインすれば目印の経路に届く（401 は経路が無いせいではない）。定義の無いパスは 404 になる
    authed = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    login = urllib.request.Request(
        COPY + "/api/v1/login",
        data=json.dumps({"login_id": "demo_staff", "password": "lab-demo-pass-0001"}).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with authed.open(login, timeout=20) as r:
            login_code = r.status
    except urllib.error.HTTPError as e:
        login_code = e.code
    if login_code != 200:
        fail(f"login on the copy failed: {login_code}")
    for path, expected_body in CANARIES:
        code, body = call(authed, COPY, "GET", path)
        print(f"CANARY_AFTER_LOGIN {path} -> {code} {body}")
        if code != 200 or body != expected_body:
            fail(f"after login, GET {path} should reach the canary: got {code} {body[:100]!r}")
    code, _ = call(authed, COPY, "GET", "/api/v1/lab-undefined-path")
    print(f"UNDEFINED_PATH_AFTER_LOGIN -> {code}")
    if code != 404:
        fail(f"after login, an undefined path should be 404: got {code}")
finally:
    server.should_exit = True
    thread.join(timeout=10)


# WebSocket：このアプリは HTTP だけを扱う。確認を書かずに足した WebSocket の経路に、接続を受け付けさせない
async def websocket_probe(asgi_app):
    """ASGI のアプリへ WebSocket の接続を1回送り、アプリが返したメッセージを (type, code) の並びで返す"""
    sent = []
    incoming = [{"type": "websocket.connect"}]

    async def receive():
        if incoming:
            return incoming.pop(0)
        return {"type": "websocket.disconnect", "code": 1000}

    async def send(message):
        sent.append((message["type"], message.get("code")))

    scope = {
        "type": "websocket", "asgi": {"version": "3.0"}, "http_version": "1.1", "scheme": "ws",
        "path": "/api/v1/lab-canary-ws", "raw_path": b"/api/v1/lab-canary-ws", "root_path": "",
        "query_string": b"", "headers": [], "client": ("127.0.0.1", 50000), "server": ("127.0.0.1", 8001),
        "subprotocols": [], "state": {}, "app": main.app,
    }
    await asgi_app(scope, receive, send)
    return sent


# 正の対照：ミドルウェアを通さずに経路の表（router）へ直接送ると、目印の経路は接続を受け付ける。
# これで、下の拒否が「経路の側で閉じた」せいではなく、ミドルウェアが止めたことによると分かる
ws_direct = asyncio.run(websocket_probe(main.app.router))
print("CANARY_WEBSOCKET_DIRECT_TO_ROUTER:", ws_direct)
if not ws_direct or ws_direct[0] != ("websocket.accept", None):
    fail(f"positive control failed: the WebSocket canary did not accept when called without the middleware: {ws_direct}")

# 本番と同じ入口（ミドルウェアを含むアプリ全体）では、受け付けずに 1008（ポリシー違反）で閉じる
ws_sent = asyncio.run(websocket_probe(main.app))
print("CANARY_WEBSOCKET_WITHOUT_LOGIN:", ws_sent)
if ws_sent != [("websocket.close", 1008)]:
    fail(f"a WebSocket route added without any check was not refused: {ws_sent}")
PY
echo ""

echo "=== [6] 構成層：ホストに出ているのは入口(127.0.0.1:${GATE_PORT})だけ。db は internal のネットワークにだけつながり、api は非root ==="
python3 - "$GATE_PORT" <<'PY'
import json, subprocess, sys

gate_port = sys.argv[1]


def fail(msg):
    print(f"FAIL [6]: {msg}", file=sys.stderr)
    sys.exit(1)


def run(*cmd, timeout=60):
    return subprocess.run(list(cmd), capture_output=True, text=True, timeout=timeout)


def must(*cmd):
    p = run(*cmd)
    if p.returncode != 0:
        fail(f"command failed ({' '.join(cmd)}): {p.stderr.strip()[:300]}")
    return p.stdout


cids = must("docker", "compose", "ps", "-q").split()
if not cids:
    fail("no running containers in this Compose project")
by_service = {}
for c in json.loads(must("docker", "inspect", *cids)):
    by_service[c["Config"]["Labels"].get("com.docker.compose.service", "?")] = c
if set(by_service) != {"db", "api", "gate"}:
    fail(f"expected services db/api/gate, got: {sorted(by_service)}")

# (a) ホストへの公開：入口の 80/tcp が 127.0.0.1:<入口のポート> に出ているだけ
published = set()
for service, c in sorted(by_service.items()):
    for port, binds in sorted((c["NetworkSettings"].get("Ports") or {}).items()):
        for b in binds or []:
            published.add((service, port, b.get("HostIp", ""), b.get("HostPort", "")))
for row in sorted(published):
    print("PUBLISHED: {} {} -> {}:{}".format(*row))
for service, port, host_ip, host_port in sorted(published):
    if service != "gate":
        fail(f"{service}:{port} is unexpectedly published on host ({host_ip}:{host_port})")
    if host_ip != "127.0.0.1":
        fail(f"gate is published on {host_ip}:{host_port}; it must be bound to 127.0.0.1 only")
if published != {("gate", "80/tcp", "127.0.0.1", gate_port)}:
    fail(f"expected only gate 80/tcp on 127.0.0.1:{gate_port}, got: {sorted(published)}")

# (b) ネットワーク：db がつながるネットワークはすべて internal。入口（gate）は db と同じネットワークにいない
nets = {s: (c["NetworkSettings"].get("Networks") or {}) for s, c in by_service.items()}
if not nets["db"]:
    fail("db is not attached to any network")
for name in sorted(nets["db"]):
    info = json.loads(must("docker", "network", "inspect", nets["db"][name]["NetworkID"]))[0]
    print(f"DB_NETWORK: {name} internal={str(info.get('Internal')).lower()}")
    if info.get("Internal") is not True:
        fail(f"db is attached to a network that is not internal: {name}")
shared = sorted(set(nets["gate"]) & set(nets["db"]))
print("NETWORKS_SHARED_BY_GATE_AND_DB:", shared)
if shared:
    fail(f"gate shares a network with db: {shared}")

# (c) 実際に届くか。正の対照：gate から api:8000 に届く／api から db:5432 に届く。そのうえで gate から db:5432 には届かない
db_ip = next(iter(nets["db"].values())).get("IPAddress", "")
if not db_ip:
    fail("could not read the db container's address")
p = run("docker", "compose", "exec", "-T", "gate", "nc", "-z", "-w", "3", "api", "8000")
print("GATE_TO_API_8000_NC_EXIT:", p.returncode)
if p.returncode != 0:
    fail(f"positive control failed: gate cannot reach api:8000 ({p.stderr.strip()[:200]})")
probe = "import socket,sys; socket.create_connection((sys.argv[1], 5432), timeout=3).close()"
p = run("docker", "compose", "exec", "-T", "api", "python3", "-c", probe, db_ip)
print("API_TO_DB_5432_CONNECT_EXIT:", p.returncode)
if p.returncode != 0:
    fail(f"positive control failed: api cannot reach db:5432 ({p.stderr.strip()[-200:]})")
p = run("docker", "compose", "exec", "-T", "gate", "nc", "-z", "-w", "3", db_ip, "5432")
print("GATE_TO_DB_5432_NC_EXIT:", p.returncode)
if p.returncode == 0:
    fail("gate can reach db:5432 directly")
if p.returncode != 1:
    fail(f"the probe from gate to db did not run as expected (exit {p.returncode}): {p.stderr.strip()[:200]}")

# (d) api は非root で動いている
uid = must("docker", "compose", "exec", "-T", "api", "id", "-u").strip()
print("API_UID:", uid)
if not uid.isdigit() or uid == "0":
    fail(f"api runs as root or the user could not be read (uid={uid!r})")
PY

# (e) main が直通口に使っていたポート。このプロジェクトが出していないことは (a) で確かめた。接続できないことも確かめる
set +e
"${CURL[@]}" "http://127.0.0.1:${DIRECT_PORT}/health" >/dev/null 2>&1
RC=$?
set -e
echo "DIRECT_PORT_CURL_EXIT_CODE:${RC}"
if [ "$RC" -ne 7 ]; then
  echo "FAIL [6]: something is listening on 127.0.0.1:${DIRECT_PORT} (curl exit ${RC}; 7 = could not connect was expected). This project does not publish that port, so it belongs to another process, for example the main branch still running. Stop it, or pass a free port as LAB_DIRECT_PORT." >&2
  exit 1
fi
echo "EXPECTED_COULD_NOT_CONNECT"
echo ""

echo "=== [7] セッション：間違ったパスワードは 401、ログアウト後は同じクッキーで取得できない ==="
CODE="$(http -H 'Content-Type: application/json' -d '{"login_id":"demo_staff","password":"wrong-password"}' "${GATE}/api/v1/login")"
check "[7a] 間違ったパスワードでログイン -> 401" "$CODE" "401" "invalid_credentials"
CODE="$(http -b "$TMP_JAR" -X POST "${GATE}/api/v1/logout")"
check "[7b] ログアウト -> 200" "$CODE" "200" "logged_out"
CODE="$(http -b "$TMP_JAR" "${GATE}/api/v1/registry/export")"
check "[7c] ログアウト後に同じクッキーで一括出力 -> 401" "$CODE" "401" "login_required"
echo ""

echo "ALL FIXED VERIFICATION CHECKS PASSED"
