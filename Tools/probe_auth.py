"""Read-only check of the signed-in APIs with YOUR test account. Run it yourself:

    python Tools/probe_auth.py teswirler
    python Tools/probe_auth.py makalam

The password is read with getpass (not echoed, not stored, not logged). The script performs only
sign-in and GET requests: profile, conversation list, one conversation's messages. It prints the
*field names* and counts of each response, not message texts, so the output can be pasted into the
README / an issue to confirm the shapes the iOS clients expect. Nothing is posted or sent.
"""
from __future__ import annotations

import getpass
import http.cookiejar
import json
import sys
import urllib.error
import urllib.parse
import urllib.request

UA = "Teswirim-probe/1.0"


def opener():
    jar = http.cookiejar.CookieJar()
    return urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar)), jar


def call(op, url, *, data=None, headers=None, method=None):
    req = urllib.request.Request(url, data=data, headers={"User-Agent": UA, **(headers or {})}, method=method)
    try:
        with op.open(req, timeout=30) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()


def shape(value, depth=0):
    """Field names / types only — never values."""
    if depth > 3:
        return "…"
    if isinstance(value, dict):
        return {k: shape(v, depth + 1) for k, v in value.items()}
    if isinstance(value, list):
        return [f"{len(value)} items", shape(value[0], depth + 1)] if value else ["0 items"]
    return type(value).__name__


def show(title, status, body):
    print(f"\n== {title}: HTTP {status}")
    try:
        print(json.dumps(shape(json.loads(body)), indent=1, ensure_ascii=False)[:3000])
    except ValueError:
        print(f"(non-JSON, {len(body)} bytes)")


def teswirler():
    api = "https://api.teswirler.com"
    op, _ = opener()
    ident = input("Teswirler e-mail/username (test account): ").strip()
    pw = getpass.getpass("Password (hidden): ")
    hdr = {"Content-Type": "application/json", "X-Auth-Transport": "cookie", "Origin": "https://teswirler.com"}
    status, body = call(op, api + "/auth/login", data=json.dumps({"identifier": ident, "password": pw}).encode(), headers=hdr)
    del pw
    if status >= 300:
        print("login failed:", status)
        return
    token = json.loads(body)["data"]["token"]["accessToken"]
    auth = {"Authorization": "Bearer " + token}
    show("GET /auth/me", *call(op, api + "/auth/me", headers=auth))
    status, body = call(op, api + "/conversations?skip=0&take=5", headers=auth)
    show("GET /conversations", status, body)
    data = json.loads(body).get("data") if status < 300 else None
    rows = data if isinstance(data, list) else (data or {}).get("items", [])
    if rows:
        cid = urllib.parse.quote(str(rows[0]["id"]), safe="")
        show("GET /conversations/{id}/messages", *call(op, f"{api}/conversations/{cid}/messages?skip=0&take=5", headers=auth))
    status, body = call(op, api + "/auth/me", headers=auth)
    me = json.loads(body).get("data", {}) if status < 300 else {}
    if me.get("username"):
        show("GET /pikirler/user/{username}", *call(op, f"{api}/pikirler/user/{urllib.parse.quote(me['username'])}?take=3", headers=auth))


def makalam():
    base = "https://makalam.com"
    op, jar = opener()
    call(op, base + "/login/", headers={"Accept": "text/html"})
    csrf = next((c.value for c in jar if c.name == "csrftoken"), None)
    print("csrftoken cookie after GET /login/:", "present" if csrf else "MISSING")
    if not csrf:
        return
    ident = input("Makalam username (test account): ").strip()
    pw = getpass.getpass("Password (hidden): ")
    # Same fields and route action as the app (`website` is the empty bot honeypot of the web form).
    form = urllib.parse.urlencode({"csrfmiddlewaretoken": csrf, "website": "", "username": ident, "password": pw}).encode()
    del pw
    status, body = call(op, base + "/login/_.data", data=form, headers={
        "Content-Type": "application/x-www-form-urlencoded", "Accept": "text/x-script",
        "Origin": base, "Referer": base + "/login/", "X-CSRFToken": csrf})
    text = body.decode("utf-8", "replace")
    print("POST /login/_.data:", status, "| redirect:", "SingleFetchRedirect" in text,
          "| wrongLogin:", '"wrongLogin",true' in text,
          "| session cookie:", "present" if any(c.name == "sessionid" for c in jar) else "missing")
    status, body = call(op, base + "/_.data", headers={"Accept": "text/x-script"})
    print(f"\n== GET /_.data: HTTP {status} — signed in:", '"user",{' in body.decode("utf-8", "replace") or '"username"' in body.decode("utf-8", "replace"))
    show("GET /chat-api/conversations", *call(op, base + "/chat-api/conversations", headers={"Accept": "application/json"}))
    show("GET /chat-api/unread", *call(op, base + "/chat-api/unread", headers={"Accept": "application/json"}))


if __name__ == "__main__":
    {"teswirler": teswirler, "makalam": makalam}.get(sys.argv[1] if len(sys.argv) > 1 else "", lambda: print(__doc__))()
