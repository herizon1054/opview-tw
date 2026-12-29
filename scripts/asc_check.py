#!/usr/bin/env python3
"""TestFlight 上傳前的檢查（ci.yml 的 testflight-check，跑在 Linux，不花 macOS 時間）。

只用 Python 內建模組與系統的 openssl。讀環境變數：
  ASC_KEY_ID、ASC_ISSUER_ID、ASC_KEY_P8、APPLE_TEAM_ID（GitHub secrets）、IOS_BUNDLE_ID（GitHub variable）
檢查：五個都有設定 → 金鑰格式正確 → Apple 接受這把金鑰 → App Store Connect 已經有這個 Bundle ID 的 App。
不會印出任何金鑰內容。
"""
import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

API = 'https://api.appstoreconnect.apple.com'
NEED = [
    ('ASC_KEY_ID', 'secret', '金鑰 ID（10 碼英數）', r'[A-Z0-9]{8,14}'),
    ('ASC_ISSUER_ID', 'secret', '核發者 ID（Issuer ID）', r'[0-9a-fA-F-]{36}'),
    ('ASC_KEY_P8', 'secret', 'AuthKey_….p8 的全部內容', None),
    ('APPLE_TEAM_ID', 'secret', '團隊 ID（10 碼英數）', r'[A-Z0-9]{10}'),
    ('IOS_BUNDLE_ID', 'variable', 'App 的 Bundle ID', r'[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+'),
]


def fail(*lines):
    text = '\n'.join(lines)
    print(f'::error::{lines[0]}')
    print(text)
    summary = os.environ.get('GITHUB_STEP_SUMMARY')
    if summary:
        with open(summary, 'a', encoding='utf-8') as f:
            f.write('### TestFlight 沒有上傳\n' + text + '\n')
    sys.exit(1)


def b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b'=').decode()


def der_to_raw(der):
    """ECDSA 簽章 DER → r||s（各 32 bytes），JWT ES256 要這個格式"""
    i = 2 if der[1] < 0x80 else 3
    out = b''
    for _ in range(2):
        assert der[i] == 2
        n = der[i + 1]
        out += der[i + 2:i + 2 + n].lstrip(b'\0').rjust(32, b'\0')
        i += 2 + n
    return out


def token(key_id, issuer, p8, now=None):
    now = int(now or time.time())
    head = b64(json.dumps({'alg': 'ES256', 'kid': key_id, 'typ': 'JWT'}).encode())
    body = b64(json.dumps({'iss': issuer, 'iat': now, 'exp': now + 600, 'aud': 'appstoreconnect-v1'}).encode())
    msg = f'{head}.{body}'.encode()
    with tempfile.NamedTemporaryFile('w', suffix='.p8') as f:  # 權限 600，用完就刪
        f.write(p8.strip() + '\n')
        f.flush()
        r = subprocess.run(['openssl', 'dgst', '-sha256', '-sign', f.name], input=msg, capture_output=True)
    if r.returncode != 0:
        return None
    return f'{head}.{body}.{b64(der_to_raw(r.stdout))}'


def get(path, tok):
    req = urllib.request.Request(API + path, headers={'Authorization': f'Bearer {tok}'})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.load(r)


def main():
    env = {n: os.environ.get(n, '').strip() for n, *_ in NEED}
    missing = [f'- {n}（{kind}）：{what}' for n, kind, what, _ in NEED if not env[n]]
    if missing:
        fail('還沒有設定 TestFlight 需要的項目，沒有開始編譯。', *missing,
             '到 repo 的 Settings → Secrets and variables → Actions 設定，步驟見 TESTFLIGHT_zh-TW.md。')
    for n, _, what, pat in NEED:
        if pat and not re.fullmatch(pat, env[n]):
            fail(f'{n} 的格式不對，應該是：{what}。請重新複製，不要多貼空白或引號。')
    if 'BEGIN PRIVATE KEY' not in env['ASC_KEY_P8']:
        fail('ASC_KEY_P8 的格式不對：要貼 .p8 檔案的全部內容，包含 BEGIN 和 END 那兩行。')
    if env['IOS_BUNDLE_ID'].startswith('org.dragonpilot.'):
        fail('IOS_BUNDLE_ID 不能用 org.dragonpilot 開頭：那是原作者的網域，請用自己的。')
    tok = token(env['ASC_KEY_ID'], env['ASC_ISSUER_ID'], env['ASC_KEY_P8'])
    if tok is None:
        fail('ASC_KEY_P8 不是有效的金鑰，請重新貼上 .p8 檔案的全部內容。')
    try:
        q = urllib.parse.urlencode({'filter[bundleId]': env['IOS_BUNDLE_ID'], 'fields[apps]': 'bundleId,name'})
        apps = get(f'/v1/apps?{q}', tok).get('data', [])
    except urllib.error.HTTPError as e:
        if e.code == 401:
            fail('Apple 不接受這把金鑰（401）。請確認 ASC_KEY_ID、ASC_ISSUER_ID 和 .p8 是同一把，而且沒有被撤銷。')
        if e.code == 403:
            fail('金鑰權限不足，或有新的 Apple 合約還沒同意（403）。請登入 App Store Connect 看有沒有提示，並確認金鑰的權限是「管理」。')
        fail(f'連到 App Store Connect 失敗（HTTP {e.code}），請稍後再試。')
    except (urllib.error.URLError, TimeoutError) as e:
        fail(f'連不到 App Store Connect：{e}')
    # filter 是前綴比對，要自己再比一次
    if not any(a['attributes'].get('bundleId') == env['IOS_BUNDLE_ID'] for a in apps):
        fail(f"App Store Connect 還沒有 Bundle ID 是 {env['IOS_BUNDLE_ID']} 的 App。請先建立 App，步驟見 TESTFLIGHT_zh-TW.md。")
    print('檢查通過：金鑰有效，App Store Connect 已經有這個 App。')


if __name__ == '__main__':
    main()
