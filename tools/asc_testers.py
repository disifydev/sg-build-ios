#!/usr/bin/env python3
"""TestFlight-тестеры Sguardo через App Store Connect API.

Ключ и идентификаторы берутся только из переменных окружения (секреты GitHub):
  ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_P8_B64 (или ASC_KEY_CONTENT) — base64 файла .p8.
Ничего секретного не печатает. Почты тестеров в логе маскируются (репозиторий публичный).

  python asc_testers.py list
  python asc_testers.py add EMAIL FIRST LAST [GROUP_NAME] [--invite]

GROUP_NAME пустой = внутренняя группа приложения. Во внутреннюю группу можно добавить
только пользователя App Store Connect; с --invite скрипт сам пришлёт приглашение в команду
(роль MARKETING, видно только Sguardo), а после его принятия надо запустить add ещё раз.
"""
import base64
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

import jwt

API = "https://api.appstoreconnect.apple.com"
BUNDLE_ID = os.environ.get("BUNDLE_ID", "dev.disify.batch")


def die(msg):
    print(f"::error::{msg}")
    sys.exit(1)


def load_key():
    def dec(name):
        v = os.environ.get(name, "").strip()
        if not v:
            return None
        try:
            raw = base64.b64decode(v)
        except Exception:
            die(f"{name}: не base64")
        return raw.decode()

    p8, content = dec("ASC_KEY_P8_B64"), dec("ASC_KEY_CONTENT")
    norm = lambda s: "".join(s.split())
    if p8 and content and norm(p8) != norm(content):
        print("::warning::ASC_KEY_P8_B64 и ASC_KEY_CONTENT — разные ключи; беру ASC_KEY_CONTENT (он в паре с ASC_KEY_ID в build.yml)")
        return content
    if p8 and content:
        print("ключ: ASC_KEY_P8_B64 совпадает с ASC_KEY_CONTENT")
    return p8 or content or die("нет ASC_KEY_P8_B64 / ASC_KEY_CONTENT")


KEY = load_key()
KID = os.environ.get("ASC_KEY_ID") or die("нет ASC_KEY_ID")
ISS = os.environ.get("ASC_ISSUER_ID") or die("нет ASC_ISSUER_ID")


def token():
    now = int(time.time())
    return jwt.encode({"iss": ISS, "iat": now, "exp": now + 1100, "aud": "appstoreconnect-v1"},
                      KEY, algorithm="ES256", headers={"kid": KID, "typ": "JWT"})


def call(method, path, body=None, ok_404=False):
    req = urllib.request.Request(API + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": f"Bearer {token()}", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            t = r.read()
            return json.loads(t) if t else {}
    except urllib.error.HTTPError as e:
        if ok_404 and e.code == 404:
            return None
        try:
            errs = json.loads(e.read()).get("errors", [])
            detail = "; ".join(f"{x.get('code')}: {x.get('detail') or x.get('title')}" for x in errs)
        except Exception:
            detail = ""
        hint = " (роль ключа API не даёт этого права)" if e.code == 403 else ""
        die(f"{method} {path.split('?')[0]} -> HTTP {e.code}{hint} {detail}")


def q(params):
    return "?" + urllib.parse.urlencode(params)


def mask(email):
    user, _, dom = email.partition("@")
    return (user[:1] + "***@" + dom[:1] + "***") if dom else "***"


def app_id():
    d = call("GET", "/v1/apps" + q({"filter[bundleId]": BUNDLE_ID, "fields[apps]": "name,bundleId"}))["data"]
    if not d:
        die(f"приложение {BUNDLE_ID} не найдено этим ключом")
    a = d[0]
    print(f"приложение: {a['attributes']['name']} ({a['attributes']['bundleId']}), id {a['id']}")
    return a["id"]


def groups(aid):
    return call("GET", f"/v1/apps/{aid}/betaGroups" + q({"limit": 50}))["data"]


def pick_group(aid, name):
    gs = groups(aid)
    if name:
        for g in gs:
            if g["attributes"]["name"].strip().lower() == name.strip().lower():
                return g
        die(f"группа «{name}» не найдена; есть: " + ", ".join(g["attributes"]["name"] for g in gs))
    internal = [g for g in gs if g["attributes"].get("isInternalGroup")]
    if not internal:
        die("у приложения нет внутренней группы")
    return internal[0]


def cmd_list():
    aid = app_id()
    for g in groups(aid):
        a = g["attributes"]
        testers = call("GET", f"/v1/betaGroups/{g['id']}/betaTesters" + q({"limit": 200, "fields[betaTesters]": "email,state"}))["data"]
        kind = "внутренняя" if a.get("isInternalGroup") else "внешняя"
        print(f"- {a['name']} [{kind}] id {g['id']}: тестеров {len(testers)}, все сборки: {a.get('hasAccessToAllBuilds')}")
        for t in testers:
            print(f"    {mask(t['attributes'].get('email') or '')}  {t['attributes'].get('state') or ''}")
    # проверка права на приглашения в команду (только чтение)
    try:
        call("GET", "/v1/userInvitations" + q({"limit": 1}))
        print("доступ к приглашениям в команду: да")
    except SystemExit:
        print("::warning::нет доступа к приглашениям в команду — invite=true работать не будет")
    print("проверка прав: OK")


def cmd_add(email, first, last, group_name, invite):
    if not email or "@" not in email:
        die("нужен email")
    aid = app_id()
    g = pick_group(aid, group_name)
    gname, internal = g["attributes"]["name"], g["attributes"].get("isInternalGroup")
    print(f"группа: {gname} ({'внутренняя' if internal else 'внешняя'})")

    if internal:
        users = call("GET", "/v1/users" + q({"filter[username]": email, "limit": 1}))["data"]
        if not users:
            pend = call("GET", "/v1/userInvitations" + q({"filter[email]": email, "limit": 1}))["data"]
            if pend:
                print(f"{mask(email)} ещё не принял(а) приглашение в команду; после принятия запустите add снова")
                return
            if not invite:
                die(f"{mask(email)} не пользователь App Store Connect; во внутреннюю группу нужно сначала пригласить в команду (invite=true)")
            call("POST", "/v1/userInvitations", {"data": {"type": "userInvitations",
                 "attributes": {"email": email, "firstName": first or "Tester", "lastName": last or "Sguardo",
                                "roles": ["MARKETING"], "allAppsVisible": False, "provisioningAllowed": False},
                 "relationships": {"visibleApps": {"data": [{"type": "apps", "id": aid}]}}}})
            print(f"приглашение в команду отправлено {mask(email)} (роль MARKETING, видно только Sguardo); после принятия запустите add снова")
            return

    found = call("GET", "/v1/betaTesters" + q({"filter[email]": email, "limit": 1}))["data"]
    if found:
        tid = found[0]["id"]
        call("POST", f"/v1/betaGroups/{g['id']}/relationships/betaTesters",
             {"data": [{"type": "betaTesters", "id": tid}]})
    else:
        call("POST", "/v1/betaTesters", {"data": {"type": "betaTesters",
             "attributes": {"email": email, "firstName": first or "", "lastName": last or ""},
             "relationships": {"betaGroups": {"data": [{"type": "betaGroups", "id": g["id"]}]}}}})
    print(f"{mask(email)} добавлен(а) в группу «{gname}»")


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if a != "--invite"]
    invite = "--invite" in sys.argv
    if not args or args[0] == "list":
        cmd_list()
    elif args[0] == "add":
        args += [""] * 5
        cmd_add(args[1].strip(), args[2].strip(), args[3].strip(), args[4].strip(), invite)
    else:
        die("действие: list или add")
