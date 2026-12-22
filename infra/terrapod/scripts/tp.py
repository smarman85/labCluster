"""Minimal Terrapod API helper (stdlib only): local login + JSON:API requests.

Env (defaults are the lab's):
  TERRAPOD_URL       https://terrapod.localhost:8443
  TERRAPOD_CA        <repo>/sensitive/tls/lab-ca.pem
  TERRAPOD_EMAIL     admin
  TERRAPOD_PASSWORD  terrapod
"""
import base64, hashlib, json, os, secrets, ssl, urllib.error, urllib.parse, urllib.request
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
BASE = os.environ.get("TERRAPOD_URL", "https://terrapod.localhost:8443").rstrip("/")
CTX = ssl.create_default_context(cafile=os.environ.get("TERRAPOD_CA", str(REPO / "sensitive/tls/lab-ca.pem")))
JA = "application/vnd.api+json"


def req(method, path, token=None, body=None, form=None):
    """Returns (status, parsed JSON or text). Never raises on HTTP errors."""
    h = {"Accept": JA}
    data = None
    if token:
        h["Authorization"] = f"Bearer {token}"
    if body is not None:
        h["Content-Type"] = JA
        data = json.dumps(body).encode()
    if form is not None:
        h["Content-Type"] = "application/x-www-form-urlencoded"
        data = urllib.parse.urlencode(form).encode()
    r = urllib.request.Request(BASE + path, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(r, context=CTX, timeout=30) as resp:
            raw = resp.read()
            return resp.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, raw.decode()[:400]


def login(email=None, password=None):
    """Local-auth login (PKCE): POST /api/v1/auth/local/authorize -> code -> POST /api/v1/auth/token."""
    email = email or os.environ.get("TERRAPOD_EMAIL", "admin")
    password = password or os.environ.get("TERRAPOD_PASSWORD", "terrapod")
    verifier = secrets.token_urlsafe(48)
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    s, b = req("POST", "/api/v1/auth/local/authorize", body={
        "email": email, "password": password, "code_challenge": challenge, "code_challenge_method": "S256"})
    if s != 200:
        raise SystemExit(f"login failed: {s} {b}")
    s, t = req("POST", "/api/v1/auth/token", form={
        "grant_type": "authorization_code", "code": b["code"], "code_verifier": verifier})
    if s != 200:
        raise SystemExit(f"token exchange failed: {s} {t}")
    return t["session_token"]


def workspace_id(token, name):
    s, b = req("GET", f"/api/tfe/v2/organizations/default/workspaces/{name}", token)
    if s != 200:
        raise SystemExit(f"workspace {name!r}: {s} {b}")
    return b["data"]["id"]
