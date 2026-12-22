# GAS 生成プロンプト（HO1）

original の「プロンプト - Get Harvest Data from Gas / Spread Sheet」を元に改訂したもの。
生成 AI（Gemini / ChatGPT / Claude など）にそのまま貼り付けて使う。

## 改訂点（original からの差分）

| # | 変更 | 理由 |
|---|---|---|
| 1 | エンドポイントを `https://api.soracom.io`（日本カバレッジ）に統一 | original は表示とリンク先が食い違っていた |
| 2 | 取得開始時刻を「シートに書き込み済みの最新 timestamp の直後」に変更。シートが空なら「過去 N 日分」 | 固定幅（現在から 5 分前まで）だと、トリガーが遅れた・止まった間のデータが抜ける。溜まっている過去データも取り込める |
| 3 | 1000 件を超えるときのページ送り（`x-soracom-next-key`）を追加 | 初回の取り込みや停止明けで 1000 件を超えることがある |
| 4 | 重複チェックは「シート末尾の一定行数」と突き合わせる保険として残す | 2 の方式で重複はほぼ起きないが、手動実行との重なりに備える |
| 5 | 同時実行の防止（LockService）、実行時間の上限チェック、書き込みの一括化を追加 | GAS の 1 回あたり 6 分の実行制限に備える |
| 6 | トリガーを作る関数も生成させる | 読者が画面操作なしでトリガーを設定できるように |
| 7 | IMSI ごとの 3 秒待ちを 1 秒に短縮（次のページ取得の前にも 1 秒）し、HTTP 429 のときは待って再試行（2026-11-25） | データ取得 API のレート制限は 1 分 3,000 回（実測）。3 秒の固定待ちが実行時間の大半を占め GAS の上限に早く当たっていた。一方で読者がレート制限に当たる可能性は下げたいので 1 秒の余裕は残す |
| 8 | `content` が `{"payload":"<Base64>"}` の場合は Base64 を戻した JSON のキーを列にする（2026-12-02） | デバイスが UDP / TCP で送り、バイナリパーサーを使っていないと Harvest Data は payload 変換（Base64）で保存する。コンソールでは自動で戻して表示されるので気づきにくい。バイナリパーサー `@json` を後から入れても過去データは payload のまま残る |

---

## プロンプト本文

Google Apps Script（GAS）のコードを、以下の目的・要件・制約に合う形で生成してください。

### 目的

IoT プラットフォーム「SORACOM Harvest Data」に蓄積されたデータを SORACOM API で定期的に取得し、Google スプレッドシートに自動で追記・蓄積する。

### 要件

**実行方法**
- 時間主導型トリガー（例: 5 分おき）で実行されるメイン関数を作る
- トリガーを作成する関数（`setupTrigger`）も用意する。既に同じ関数のトリガーがあれば作り直す

**SORACOM API の呼び出し**
- エンドポイントは日本カバレッジの `https://api.soracom.io` を使う（グローバルカバレッジの `https://g.api.soracom.io` は使わない）
- Auth API（`POST /v1/auth`）に `authKeyId` と `authKey` を送り、レスポンスの `apiKey` と `token` を取得する
  ```
  curl -X POST 'https://api.soracom.io/v1/auth' \
    -H 'Content-Type: application/json' \
    -d '{"authKeyId": "{authKeyId}", "authKey": "{authKey}"}'
  ```
- データ取得には `GET /v1/data/Subscriber/{IMSI}` を使う
  ```
  curl -X GET 'https://api.soracom.io/v1/data/Subscriber/{IMSI}?from={from_msec}&to={to_msec}&sort=asc&limit=1000' \
    -H 'X-Soracom-API-Key: {apiKey}' \
    -H 'X-Soracom-Token: {token}'
  ```
  - `sort` は `asc`（古い順）、`limit` は最大の `1000`
  - 1000 件を超える場合、レスポンスヘッダー `x-soracom-next-key` の値をクエリパラメーター `last_evaluated_key` に付けて次のページを取得する。ヘッダーが無くなるまで繰り返す
- `{IMSI}` は複数指定（カンマ区切り）を想定する。データ取得 API を続けて呼ぶとき（次の IMSI、次のページ）は、その前に 1 秒待つ（1 回目は待たない）
- レート制限への対応: API が HTTP 429 を返したときだけ、レスポンスヘッダー `X-Soracom-Ratelimit-Seconds-Before-Refresh` の秒数（無ければ 1 秒、2 秒、4 秒と倍に）待って再試行する。再試行は最大 3 回、1 回の待ちは最大 60 秒。認証 API とデータ取得 API の両方に適用する（ヘッダー名は大文字小文字を区別しない）

**取得期間**
- `to` は現在時刻
- `from` は、シートに書き込み済みのその IMSI のデータのうち、最新の `timestamp` + 1 ミリ秒
- シートにその IMSI のデータがまだ無い場合は、現在時刻から「過去 N 日」（スクリプトプロパティ `INITIAL_LOOKBACK_DAYS`、未設定なら 30）

**重複の排除（保険）**
- シート末尾の最大 50 行の「timestamp と resourceId の組」を集め、取得データに同じ組があればスキップする

**シートの形式**
- 書き込み先のシート名はスクリプトプロパティ `SHEET_NAME`（未設定なら `harvest`）。シートが無ければ作る
- 1 行目は列名（ヘッダー）として扱う
  - A 列「入力時刻」: GAS の実行日時（`yyyy/MM/dd HH:mm:ss`、Asia/Tokyo）
  - B 列「SORACOM受信時刻」: `time` を `yyyy/MM/dd HH:mm:ss`（Asia/Tokyo）に変換（人が読む用）
  - C 列「受信日」: `time` の日付だけ（`yyyy/MM/dd`）（集計用）
  - D 列「timestamp」: `time` をそのまま（重複チェック用）
  - E 列「resourceId」: `resourceId`
  - F 列以降: `content`（JSON 文字列ならパースする）のキーごとに 1 列
  - パースした `content` のキーが `payload` だけで、値が文字列の場合は、Base64 としてデコードし（`Utilities.base64Decode` → `Utilities.newBlob(...).getDataAsString('UTF-8')`）、それが JSON オブジェクトならそのキーを列にする。デコードやパースに失敗したら元のまま扱い、エラーにしない
- 受信データのキーが 1 行目に無ければ、右端に列を追加する
- 値が配列やオブジェクトなら JSON 文字列にして 1 セルに入れる
- 書き込みは 1 行ずつではなく、まとめて（`setValues`）行う

**GAS の制約への対応**
- `LockService` で同時実行を防ぐ。ロックが取れなければ何もせず終了する
- 実行開始から 5 分を超えたら、それまでに書き込んだところで終了する（次回の実行で続きから取得される）
- ページを取得するたびにシートへ書き込む（途中で止まっても取り込んだ分は残る）

### 設定・制約

- 認証情報（`SORACOM_AUTH_KEY_ID`、`SORACOM_AUTH_KEY`）と `SORACOM_IMSI` はコードに直書きせず、スクリプトプロパティから取得する
- 認証情報はログに出さない
- エラー処理を入れる（API がエラーを返した場合はステータスと本文をログに出して終了する、データが無ければ何もせず終了する、など）

### 補足

- GAS の設定手順（スクリプトプロパティの登録、初回の手動実行と権限の承認、トリガー作成）も案内してください

---
⚠ 社外配布前に人によるレビューが必要 (公開前にこの行を消す)
