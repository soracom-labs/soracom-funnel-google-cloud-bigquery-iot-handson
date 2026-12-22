/**
 * SORACOM Harvest Data -> Google スプレッドシート 取り込みスクリプト（HO1）
 *
 * src/prompt.md のプロンプトから生成AIで生成したコード。
 *
 * スクリプトプロパティ:
 *   SORACOM_AUTH_KEY_ID   (必須) SAM ユーザーの認証キー ID
 *   SORACOM_AUTH_KEY      (必須) SAM ユーザーの認証キー シークレット
 *   SORACOM_IMSI          (必須) 取得対象の IMSI。複数ならカンマ区切り
 *   INITIAL_LOOKBACK_DAYS (任意) シートにデータが無いときに遡る日数。既定 30
 *   SHEET_NAME            (任意) 書き込み先シート名。既定 harvest
 */

const API_BASE = 'https://api.soracom.io/v1';
const TZ = 'Asia/Tokyo';
const FIXED_HEADERS = ['入力時刻', 'SORACOM受信時刻', '受信日', 'timestamp', 'resourceId'];
const COL_TIMESTAMP = 4; // D 列
const COL_RESOURCE_ID = 5; // E 列
const DEDUP_TAIL_ROWS = 50;
const PAGE_LIMIT = 1000;
const MAX_RUNTIME_MS = 5 * 60 * 1000;
// データ取得 API を続けて呼ぶときの間隔（レート制限に当たりにくくするための余裕）
const WAIT_BETWEEN_CALLS_MS = 1000;
// それでもレート制限（HTTP 429）が返ったときは、待って再試行する
const MAX_RETRIES = 3;
const MAX_RETRY_WAIT_MS = 60 * 1000;

/** メイン関数（トリガーから実行） */
function fetchHarvestData() {
  const startedAt = Date.now();
  dataCallCount_ = 0;
  const lock = LockService.getScriptLock();
  if (!lock.tryLock(1000)) {
    console.log('別の実行が進行中のため終了します');
    return;
  }
  try {
    const config = loadConfig_();
    const sheet = getOrCreateSheet_(config.sheetName);
    ensureFixedHeaders_(sheet);

    const auth = authenticate_(config.authKeyId, config.authKey);

    for (let i = 0; i < config.imsiList.length; i++) {
      const imsi = config.imsiList[i];
      const done = importForImsi_(sheet, auth, imsi, config.lookbackDays, startedAt);
      if (!done) {
        console.log('実行時間の上限に近づいたため、続きは次回に取得します');
        break;
      }
    }
  } catch (e) {
    console.error('取り込みに失敗しました: ' + e.message);
    throw e;
  } finally {
    lock.releaseLock();
  }
}

/** 5 分おきのトリガーを作成する（既存の同名トリガーは削除して作り直す） */
function setupTrigger() {
  const handler = 'fetchHarvestData';
  ScriptApp.getProjectTriggers()
    .filter(t => t.getHandlerFunction() === handler)
    .forEach(t => ScriptApp.deleteTrigger(t));
  ScriptApp.newTrigger(handler).timeBased().everyMinutes(5).create();
  console.log('5 分おきのトリガーを作成しました');
}

// ---------------------------------------------------------------------------
// 設定・認証
// ---------------------------------------------------------------------------

function loadConfig_() {
  const props = PropertiesService.getScriptProperties();
  const authKeyId = props.getProperty('SORACOM_AUTH_KEY_ID');
  const authKey = props.getProperty('SORACOM_AUTH_KEY');
  const imsiRaw = props.getProperty('SORACOM_IMSI');
  if (!authKeyId || !authKey || !imsiRaw) {
    throw new Error('スクリプトプロパティ SORACOM_AUTH_KEY_ID / SORACOM_AUTH_KEY / SORACOM_IMSI を設定してください');
  }
  const imsiList = imsiRaw.split(',').map(s => s.trim()).filter(Boolean);
  const lookbackDays = Number(props.getProperty('INITIAL_LOOKBACK_DAYS') || 30);
  const sheetName = props.getProperty('SHEET_NAME') || 'harvest';
  return { authKeyId, authKey, imsiList, lookbackDays, sheetName };
}

function authenticate_(authKeyId, authKey) {
  const res = fetchWithRetry_(API_BASE + '/auth', {
    method: 'post',
    contentType: 'application/json',
    payload: JSON.stringify({ authKeyId: authKeyId, authKey: authKey }),
    muteHttpExceptions: true,
  });
  if (res.getResponseCode() !== 200) {
    // 認証情報そのものはログに出さない
    throw new Error('認証に失敗しました (HTTP ' + res.getResponseCode() + ')');
  }
  const body = JSON.parse(res.getContentText());
  return { apiKey: body.apiKey, token: body.token };
}

// ---------------------------------------------------------------------------
// 取り込み
// ---------------------------------------------------------------------------

/** 1 つの IMSI について取り込む。時間切れで中断したら false を返す */
function importForImsi_(sheet, auth, imsi, lookbackDays, startedAt) {
  const now = Date.now();
  const lastTs = findLatestTimestamp_(sheet, imsi);
  const from = lastTs !== null ? lastTs + 1 : now - lookbackDays * 24 * 60 * 60 * 1000;
  const seen = collectRecentKeys_(sheet);

  let nextKey = null;
  let total = 0;
  do {
    if (Date.now() - startedAt > MAX_RUNTIME_MS) return false;

    const page = fetchPage_(auth, imsi, from, now, nextKey);
    const entries = page.entries.filter(e => {
      const key = e.time + '_' + e.resourceId;
      if (seen.has(key)) return false;
      seen.add(key);
      return true;
    });
    if (entries.length > 0) {
      appendEntries_(sheet, entries);
      total += entries.length;
    }
    nextKey = page.nextKey;
  } while (nextKey);

  console.log('IMSI ...' + imsi.slice(-4) + ': ' + total + ' 件を追記しました');
  return true;
}

let dataCallCount_ = 0;

function fetchPage_(auth, imsi, from, to, lastEvaluatedKey) {
  // 2 回目以降のデータ取得（次の IMSI・次のページ）の前に 1 秒空ける
  if (dataCallCount_++ > 0) Utilities.sleep(WAIT_BETWEEN_CALLS_MS);
  let url = API_BASE + '/data/Subscriber/' + encodeURIComponent(imsi) +
    '?from=' + from + '&to=' + to + '&sort=asc&limit=' + PAGE_LIMIT;
  if (lastEvaluatedKey) url += '&last_evaluated_key=' + encodeURIComponent(lastEvaluatedKey);

  const res = fetchWithRetry_(url, {
    method: 'get',
    headers: { 'X-Soracom-API-Key': auth.apiKey, 'X-Soracom-Token': auth.token },
    muteHttpExceptions: true,
  });
  const code = res.getResponseCode();
  if (code !== 200) {
    throw new Error('データ取得に失敗しました (HTTP ' + code + '): ' + res.getContentText());
  }
  const entries = JSON.parse(res.getContentText() || '[]');
  return { entries: entries, nextKey: getHeaderIgnoreCase_(res, 'x-soracom-next-key') };
}

/**
 * UrlFetchApp.fetch のラッパー。HTTP 429（レート制限）のときだけ、
 * X-Soracom-Ratelimit-Seconds-Before-Refresh の秒数（無ければ 1, 2, 4 秒）待って再試行する。
 * 429 以外のレスポンスはそのまま返す。
 */
function fetchWithRetry_(url, options) {
  for (let attempt = 0; ; attempt++) {
    const res = UrlFetchApp.fetch(url, options);
    if (res.getResponseCode() !== 429 || attempt >= MAX_RETRIES) return res;
    const refreshSec = Number(getHeaderIgnoreCase_(res, 'x-soracom-ratelimit-seconds-before-refresh'));
    const waitMs = Math.min(
      refreshSec > 0 ? refreshSec * 1000 : Math.pow(2, attempt) * 1000,
      MAX_RETRY_WAIT_MS
    );
    console.log('レート制限（HTTP 429）のため ' + Math.round(waitMs / 1000) + ' 秒待って再試行します');
    Utilities.sleep(waitMs);
  }
}

function getHeaderIgnoreCase_(res, name) {
  const headers = res.getAllHeaders();
  const target = name.toLowerCase();
  for (const k in headers) {
    if (k.toLowerCase() === target) {
      const v = headers[k];
      return Array.isArray(v) ? v[0] : v;
    }
  }
  return null;
}

// ---------------------------------------------------------------------------
// シート操作
// ---------------------------------------------------------------------------

function getOrCreateSheet_(name) {
  const ss = SpreadsheetApp.getActiveSpreadsheet();
  return ss.getSheetByName(name) || ss.insertSheet(name);
}

function ensureFixedHeaders_(sheet) {
  const current = sheet.getLastColumn() > 0
    ? sheet.getRange(1, 1, 1, FIXED_HEADERS.length).getValues()[0]
    : [];
  const ok = FIXED_HEADERS.every((h, i) => current[i] === h);
  if (!ok) {
    sheet.getRange(1, 1, 1, FIXED_HEADERS.length).setValues([FIXED_HEADERS]);
    sheet.setFrozenRows(1);
  }
}

function getHeaders_(sheet) {
  return sheet.getRange(1, 1, 1, sheet.getLastColumn()).getValues()[0].map(String);
}

/** シート内の、指定 IMSI の最新 timestamp（無ければ null） */
function findLatestTimestamp_(sheet, imsi) {
  const lastRow = sheet.getLastRow();
  if (lastRow < 2) return null;
  const values = sheet.getRange(2, COL_TIMESTAMP, lastRow - 1, 2).getValues(); // D:E
  let latest = null;
  for (const [ts, rid] of values) {
    if (String(rid) === imsi && typeof ts === 'number' && (latest === null || ts > latest)) {
      latest = ts;
    }
  }
  return latest;
}

/** シート末尾の「timestamp_resourceId」を集める（重複排除の保険） */
function collectRecentKeys_(sheet) {
  const keys = new Set();
  const lastRow = sheet.getLastRow();
  if (lastRow < 2) return keys;
  const n = Math.min(DEDUP_TAIL_ROWS, lastRow - 1);
  const values = sheet.getRange(lastRow - n + 1, COL_TIMESTAMP, n, 2).getValues();
  values.forEach(([ts, rid]) => keys.add(ts + '_' + rid));
  return keys;
}

function appendEntries_(sheet, entries) {
  const headers = getHeaders_(sheet);
  const runAt = Utilities.formatDate(new Date(), TZ, 'yyyy/MM/dd HH:mm:ss');

  const rows = entries.map(e => {
    const content = parseContent_(e.content);
    // 新しいキーは右端に列を追加
    Object.keys(content).forEach(k => {
      if (headers.indexOf(k) === -1) headers.push(k);
    });
    const received = new Date(e.time);
    const row = new Array(headers.length).fill('');
    row[0] = runAt;
    row[1] = Utilities.formatDate(received, TZ, 'yyyy/MM/dd HH:mm:ss');
    row[2] = Utilities.formatDate(received, TZ, 'yyyy/MM/dd');
    row[3] = e.time;
    row[4] = e.resourceId;
    Object.keys(content).forEach(k => {
      const v = content[k];
      row[headers.indexOf(k)] = (v !== null && typeof v === 'object') ? JSON.stringify(v) : v;
    });
    return row;
  });

  // ヘッダーが増えていたら書き戻す
  sheet.getRange(1, 1, 1, headers.length).setValues([headers]);
  // 列数を揃える（途中で列が増えた場合に備える）
  const width = headers.length;
  const normalized = rows.map(r => r.concat(new Array(width - r.length).fill('')));
  sheet.getRange(sheet.getLastRow() + 1, 1, normalized.length, width).setValues(normalized);
}

function parseContent_(content) {
  if (content === null || content === undefined || content === '') return {};
  if (typeof content === 'object') return decodePayload_(content);
  try {
    const parsed = JSON.parse(content);
    return (parsed !== null && typeof parsed === 'object' && !Array.isArray(parsed))
      ? decodePayload_(parsed)
      : { value: parsed };
  } catch (e) {
    return { raw: String(content) };
  }
}

/**
 * UDP / TCP で送られ payload 変換されたデータ（{"payload": "<base64>"}）を元の JSON に戻す。
 * バイナリパーサー @json を入れる前に保存されたデータ向け。戻せなければそのまま返す
 */
function decodePayload_(content) {
  const keys = Object.keys(content);
  if (keys.length !== 1 || keys[0] !== 'payload' || typeof content.payload !== 'string') return content;
  try {
    const text = Utilities.newBlob(Utilities.base64Decode(content.payload)).getDataAsString('UTF-8');
    const decoded = JSON.parse(text);
    return (decoded !== null && typeof decoded === 'object' && !Array.isArray(decoded)) ? decoded : content;
  } catch (e) {
    return content;
  }
}
