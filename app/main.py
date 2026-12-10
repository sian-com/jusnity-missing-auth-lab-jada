import hashlib
import hmac
import os
import secrets
import time

from fastapi import Depends, FastAPI, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
import psycopg
from psycopg.rows import dict_row

# 自動生成の API ドキュメント（/docs など）は出さない
app = FastAPI(
    title="Lab Expense Desk (Vulnerable Lab)",
    docs_url=None,
    redoc_url=None,
    openapi_url=None,
)

DB_DSN = os.environ.get(
    "DATABASE_URL",
    "postgresql://lab_app:lab_app_local_pass@db:5432/lab_expense",
)

SESSION_COOKIE = "lab_session"
SESSION_TTL_SECONDS = 1800
# セッションはサーバー側で持つ（キーは推測できない乱数。値はログインIDと期限）
SESSIONS: dict[str, dict] = {}

# 存在しないログインIDでも同じだけ計算して、応答時間で有無が分からないようにするための見本ハッシュ
DUMMY_PASSWORD_HASH = (
    "pbkdf2_sha256$600000$6c61622d64756d6d792d73616c742d30$"
    "529653be271d22d106644ac810a75d193a3986740deb4ec0b10dd6fd96ae0685"
)

MEMBER_COLUMNS = (
    "id, full_name, kana_name, birth_date, postal_code, address, shipping_address, "
    "phone, email, lab_cert_no, route_note, remarks, role_type"
)


class LoginRequired(Exception):
    pass


@app.exception_handler(LoginRequired)
def login_required_handler(request: Request, exc: LoginRequired):
    return JSONResponse(
        status_code=401,
        content={"error": "login_required", "message": "ログインが必要です"},
    )


def fetch_all(sql: str, params: tuple = ()) -> list[dict]:
    with psycopg.connect(DB_DSN, row_factory=dict_row) as conn:
        with conn.cursor() as cur:
            cur.execute(sql, params)
            return cur.fetchall()


def verify_password(password: str, stored: str) -> bool:
    try:
        algo, iterations, salt_hex, hash_hex = stored.split("$")
        if algo != "pbkdf2_sha256":
            return False
        calc = hashlib.pbkdf2_hmac(
            "sha256", password.encode("utf-8"), bytes.fromhex(salt_hex), int(iterations)
        )
        return hmac.compare_digest(calc, bytes.fromhex(hash_hex))
    except (ValueError, TypeError):
        return False


def require_login(request: Request) -> dict:
    """ログイン済みのセッションを確かめる。無ければ 401 を返す。"""
    token = request.cookies.get(SESSION_COOKIE, "")
    session = SESSIONS.get(token)
    if session is None:
        raise LoginRequired()
    if session["expires_at"] < time.time():
        SESSIONS.pop(token, None)
        raise LoginRequired()
    return session


class LoginBody(BaseModel):
    login_id: str = Field(max_length=32)
    password: str = Field(max_length=128)


@app.get("/health")
def health():
    return {"status": "ok", "mode": "vulnerable"}


@app.get("/ready")
def ready():
    try:
        fetch_all("SELECT 1 FROM lab_members LIMIT 1")
        return {"status": "ready", "mode": "vulnerable"}
    except Exception:
        return JSONResponse(status_code=503, content={"status": "not_ready"})


@app.post("/api/v1/login")
def login(body: LoginBody, response: Response):
    rows = fetch_all(
        "SELECT login_id, password_hash FROM lab_accounts WHERE login_id = %s",
        (body.login_id,),
    )
    stored = rows[0]["password_hash"] if rows else DUMMY_PASSWORD_HASH
    password_ok = verify_password(body.password, stored)
    if not rows or not password_ok:
        return JSONResponse(
            status_code=401,
            content={"error": "invalid_credentials", "message": "ログインIDまたはパスワードが違います"},
        )
    now = time.time()
    for old in [t for t, s in SESSIONS.items() if s["expires_at"] < now]:
        SESSIONS.pop(old, None)
    token = secrets.token_urlsafe(32)
    SESSIONS[token] = {"login_id": rows[0]["login_id"], "expires_at": now + SESSION_TTL_SECONDS}
    # ローカルの HTTP で動かす教材なので Secure 属性は付けていない（HTTPS で動かすなら付ける）
    response.set_cookie(
        SESSION_COOKIE,
        token,
        max_age=SESSION_TTL_SECONDS,
        httponly=True,
        samesite="strict",
        path="/",
    )
    return {"status": "logged_in", "login_id": rows[0]["login_id"]}


@app.post("/api/v1/logout")
def logout(request: Request, response: Response, session: dict = Depends(require_login)):
    SESSIONS.pop(request.cookies.get(SESSION_COOKIE, ""), None)
    response.delete_cookie(SESSION_COOKIE, path="/")
    return {"status": "logged_out"}


@app.get("/api/v1/me")
def me(session: dict = Depends(require_login)):
    return {"login_id": session["login_id"]}


@app.get("/api/v1/members")
def list_members(session: dict = Depends(require_login)):
    """登録されている人の一覧（氏名と権限の種別だけ）。ログインが要る。"""
    items = fetch_all("SELECT id, full_name, role_type FROM lab_members ORDER BY id")
    return {"count": len(items), "items": items}


@app.get("/api/v1/members/{member_id}")
def get_member(member_id: int, session: dict = Depends(require_login)):
    """登録されている人の1件表示（12項目）。ログインが要る。"""
    items = fetch_all(f"SELECT {MEMBER_COLUMNS} FROM lab_members WHERE id = %s", (member_id,))
    if not items:
        return JSONResponse(status_code=404, content={"error": "not_found"})
    return items[0]


@app.get("/api/v1/partners")
def list_partners(session: dict = Depends(require_login)):
    """登録されている取引先の一覧。ログインが要る。"""
    items = fetch_all("SELECT id, partner_name FROM lab_partners ORDER BY id")
    return {"count": len(items), "items": items}


@app.get("/api/v1/registry/export")
def export_registry():
    """
    登録情報の一括出力（登録されている人の12項目と、取引先の名称）。
    脆弱性：この機能にはログインの確認（Depends(require_login)）が付いていない。
    ログインを経なくても、登録情報をまとめて取得できてしまう。
    """
    members = fetch_all(f"SELECT {MEMBER_COLUMNS} FROM lab_members ORDER BY id")
    partners = fetch_all("SELECT id, partner_name FROM lab_partners ORDER BY id")
    return {
        "members": {"count": len(members), "items": members},
        "partners": {"count": len(partners), "items": partners},
    }


@app.get("/api/v1/reports/shipping-labels")
def shipping_labels():
    """
    送付先ラベル用の帳票出力（氏名・郵便番号・送付先住所）。
    脆弱性：ログインの確認を機能ごとに付ける作りなので、この機能にも付け忘れがある。
    """
    items = fetch_all(
        "SELECT id, full_name, postal_code, shipping_address FROM lab_members ORDER BY id"
    )
    return {"count": len(items), "items": items}
