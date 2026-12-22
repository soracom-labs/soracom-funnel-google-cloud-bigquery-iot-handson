"""SORACOM Harvest Data -> BigQuery 取り込み関数（HO2 / Cloud Run functions）

src/prompt.md のプロンプトから生成 AI で生成したコード。
Cloud Scheduler から 1 時間おきに HTTP で呼ばれ、呼ばれるたびに取り込みを 1 回行う。
エントリポイント: run

環境変数:
  SORACOM_AUTH_KEY_ID   (必須) SAM ユーザーの認証キー ID（Secret Manager から渡す）
  SORACOM_AUTH_KEY      (必須) SAM ユーザーの認証キー シークレット（Secret Manager から渡す）
  SORACOM_IMSI          (必須) 取得対象の IMSI。複数ならカンマ区切り
  BQ_TABLE              (必須) 書き込み先テーブル（project.dataset.table）
  INITIAL_LOOKBACK_DAYS (任意) テーブルにデータが無いときに遡る日数。既定 30
"""

import base64
import binascii
import json
import logging
import os
import re
import sys
import time
import uuid
from datetime import datetime, timezone

import functions_framework
import requests
from google.cloud import bigquery

API_BASE = "https://api.soracom.io/v1"
PAGE_LIMIT = 1000
WAIT_BETWEEN_CALLS_SEC = 1.0
MAX_RETRIES = 3
MAX_RETRY_WAIT_SEC = 60
HTTP_TIMEOUT_SEC = 30
SENSOR_KEYS = ("temp", "humi", "co2")
TABLE_PATTERN = re.compile(r"^[A-Za-z0-9_-]+\.[A-Za-z0-9_]+\.[A-Za-z0-9_]+$")

logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
log = logging.getLogger("harvest-to-bq")


# ---------------------------------------------------------------------------
# 設定
# ---------------------------------------------------------------------------

def load_config(env=os.environ):
    required = ["SORACOM_AUTH_KEY_ID", "SORACOM_AUTH_KEY", "SORACOM_IMSI", "BQ_TABLE"]
    missing = [k for k in required if not env.get(k)]
    if missing:
        raise ValueError("環境変数が未設定です: " + ", ".join(missing))
    table = env["BQ_TABLE"]
    if not TABLE_PATTERN.match(table):
        raise ValueError("BQ_TABLE は project.dataset.table 形式で指定してください")
    imsi_list = tuple(s.strip() for s in env["SORACOM_IMSI"].split(",") if s.strip())
    if not all(s.isdigit() for s in imsi_list):
        raise ValueError("SORACOM_IMSI は数字（カンマ区切り）で指定してください")
    return {
        "auth_key_id": env["SORACOM_AUTH_KEY_ID"],
        "auth_key": env["SORACOM_AUTH_KEY"],
        "imsi_list": imsi_list,
        "table": table,
        "lookback_days": int(env.get("INITIAL_LOOKBACK_DAYS") or 30),
    }


# ---------------------------------------------------------------------------
# SORACOM API
# ---------------------------------------------------------------------------

def request_with_retry(session, method, url, sleep=time.sleep, **kwargs):
    """HTTP 429 のときだけ待って再試行する。それ以外はそのまま返す"""
    for attempt in range(MAX_RETRIES + 1):
        res = session.request(method, url, timeout=HTTP_TIMEOUT_SEC, **kwargs)
        if res.status_code != 429 or attempt == MAX_RETRIES:
            return res
        refresh = res.headers.get("x-soracom-ratelimit-seconds-before-refresh")
        wait = float(refresh) if refresh and float(refresh) > 0 else 2 ** attempt
        wait = min(wait, MAX_RETRY_WAIT_SEC)
        log.info("レート制限（HTTP 429）のため %d 秒待って再試行します", wait)
        sleep(wait)
    return res


def authenticate(session, auth_key_id, auth_key):
    res = request_with_retry(session, "POST", API_BASE + "/auth",
                             json={"authKeyId": auth_key_id, "authKey": auth_key})
    if res.status_code != 200:
        # 認証情報そのものはログに出さない
        raise RuntimeError(f"SORACOM の認証に失敗しました (HTTP {res.status_code})")
    body = res.json()
    return {"X-Soracom-API-Key": body["apiKey"], "X-Soracom-Token": body["token"]}


def fetch_entries(session, headers, imsi, from_ms, to_ms, pacer, sleep=time.sleep):
    """1 つの IMSI のデータをページ送りしながら全部取る"""
    entries, next_key = [], None
    while True:
        pacer()
        params = {"from": from_ms, "to": to_ms, "sort": "asc", "limit": PAGE_LIMIT}
        if next_key:
            params["last_evaluated_key"] = next_key
        res = request_with_retry(session, "GET", f"{API_BASE}/data/Subscriber/{imsi}",
                                 sleep=sleep, headers=headers, params=params)
        if res.status_code != 200:
            raise RuntimeError(f"データ取得に失敗しました (HTTP {res.status_code}): {res.text[:200]}")
        entries = entries + res.json()
        next_key = res.headers.get("x-soracom-next-key")
        if not next_key:
            return entries


def make_pacer(sleep=time.sleep):
    """2 回目以降の呼び出しの前に 1 秒空ける関数を返す"""
    state = {"calls": 0}

    def pace():
        if state["calls"] > 0:
            sleep(WAIT_BETWEEN_CALLS_SEC)
        state["calls"] += 1
    return pace


# ---------------------------------------------------------------------------
# 変換
# ---------------------------------------------------------------------------

def parse_content(content):
    if isinstance(content, dict):
        return content
    try:
        parsed = json.loads(content)
        return parsed if isinstance(parsed, dict) else {"value": parsed}
    except (TypeError, ValueError):
        return {"raw": str(content)}


def decode_payload(content):
    """UDP / TCP で送られ payload 変換されたデータ（{"payload": "<base64>"}）を元の JSON に戻す。
    バイナリパーサー @json を入れる前に保存されたデータ向け。戻せなければそのまま返す"""
    payload = content.get("payload") if isinstance(content, dict) else None
    if not isinstance(payload, str) or len(content) != 1:
        return content
    try:
        decoded = json.loads(base64.b64decode(payload, validate=True).decode("utf-8"))
    except (binascii.Error, UnicodeDecodeError, ValueError):
        return content
    return decoded if isinstance(decoded, dict) else content


def to_number(value):
    return float(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else None


def to_row(entry, ingested_at):
    content = parse_content(entry.get("content"))
    values = decode_payload(content)  # センサー値は payload を戻した中身から読む
    ts = datetime.fromtimestamp(entry["time"] / 1000, tz=timezone.utc)
    sensors = {k: to_number(values.get(k)) for k in SENSOR_KEYS}
    return {
        "ts": ts.isoformat(timespec="milliseconds"),
        "imsi": entry["resourceId"],
        **sensors,
        # JSON 列には文字列ではなくオブジェクトのまま渡す（文字列だと JSON の「文字列値」として入るため）
        "content": content,
        "ingested_at": ingested_at,
    }


# ---------------------------------------------------------------------------
# BigQuery
# ---------------------------------------------------------------------------

def latest_ts_ms(bq, table, imsi):
    sql = f"SELECT UNIX_MILLIS(MAX(ts)) AS last_ms FROM `{table}` WHERE imsi = @imsi"
    cfg = bigquery.QueryJobConfig(query_parameters=[bigquery.ScalarQueryParameter("imsi", "STRING", imsi)])
    rows = list(bq.query(sql, job_config=cfg).result())
    return rows[0]["last_ms"] if rows and rows[0]["last_ms"] is not None else None


def merge_rows(bq, table, rows):
    """一時テーブルに読み込んでから MERGE する。追加した行数を返す"""
    staging = f"{table}_staging_{uuid.uuid4().hex[:8]}"
    try:
        load_cfg = bigquery.LoadJobConfig(schema=bq.get_table(table).schema,
                                          write_disposition="WRITE_TRUNCATE")
        bq.load_table_from_json(list(rows), staging, job_config=load_cfg).result()
        sql = f"""
            MERGE `{table}` T
            USING `{staging}` S
            ON T.imsi = S.imsi AND T.ts = S.ts
            WHEN NOT MATCHED THEN INSERT ROW
        """
        job = bq.query(sql)
        job.result()
        return job.num_dml_affected_rows or 0
    finally:
        bq.delete_table(staging, not_found_ok=True)


# ---------------------------------------------------------------------------
# メイン
# ---------------------------------------------------------------------------

def import_imsi(bq, session, headers, cfg, imsi, now_ms, pacer, sleep=time.sleep):
    last_ms = latest_ts_ms(bq, cfg["table"], imsi)
    from_ms = last_ms + 1 if last_ms is not None else now_ms - cfg["lookback_days"] * 86_400_000
    entries = fetch_entries(session, headers, imsi, from_ms, now_ms + 1, pacer, sleep)
    if not entries:
        log.info("IMSI ...%s: 新しいデータはありません", imsi[-4:])
        return 0
    ingested_at = datetime.now(timezone.utc).isoformat()
    rows = tuple(to_row(e, ingested_at) for e in entries)
    added = merge_rows(bq, cfg["table"], rows)
    log.info("IMSI ...%s: 取得 %d 件 / 追加 %d 件", imsi[-4:], len(entries), added)
    return added


def main(env=os.environ, bq=None, session=None, now_ms=None, sleep=time.sleep):
    cfg = load_config(env)
    bq = bq or bigquery.Client()
    session = session or requests.Session()
    now_ms = now_ms or int(time.time() * 1000)
    headers = authenticate(session, cfg["auth_key_id"], cfg["auth_key"])
    pacer = make_pacer(sleep)
    total = sum(import_imsi(bq, session, headers, cfg, imsi, now_ms, pacer, sleep) for imsi in cfg["imsi_list"])
    log.info("完了: 合計 %d 件を追加しました", total)
    return total


@functions_framework.http
def run(request):
    """HTTP の入口。Cloud Scheduler から呼ばれる"""
    try:
        total = main()
        return f"ok: {total} rows added", 200
    except Exception as e:  # 失敗をステータスコードで Scheduler に伝える
        log.error("取り込みに失敗しました: %s", e)
        return "error", 500


if __name__ == "__main__":  # ローカルで 1 回だけ実行する場合
    try:
        main()
    except Exception as e:
        log.error("取り込みに失敗しました: %s", e)
        sys.exit(1)
