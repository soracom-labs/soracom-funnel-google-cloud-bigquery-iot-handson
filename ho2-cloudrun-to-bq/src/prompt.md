# ジョブ生成プロンプト（HO2）

HO1 の GAS 生成プロンプトと同じ考え方で、Cloud Run functions 用の Python コードを生成 AI に書かせる。生成したコードは Cloud Run のコンソールのエディタに貼り付けてデプロイする（Cloud Shell やファイルのやり取りは不要）。

## HO1 からの主な違い

| 項目 | HO1（GAS） | HO2（Cloud Run functions） |
|---|---|---|
| 実行のしかた | 時間主導型トリガー | Cloud Scheduler が 1 時間おきに HTTP で呼ぶ（認証必須） |
| 書き込み先 | スプレッドシート | BigQuery のテーブル |
| 取得の起点 | シート内の最新 timestamp | BigQuery の IMSI ごとの最新 ts |
| 重複の排除 | シート末尾 50 行と突き合わせ | 一時テーブルに入れてから MERGE（同じ IMSI・同じ時刻の行は足さない） |
| 認証キーの置き場所 | スクリプトプロパティ | Secret Manager（環境変数として渡す） |
| 列の決め方 | 受信したキーに合わせて自動で増える | 事前に決めた列（temp / humi / co2）＋元のデータをそのまま入れる列 |

## 自分のデバイスに合わせるところ
- 「テーブルの列」の `temp` / `humi` / `co2` を、自分のデータのキーに置き換える（`create_table.sql` の列も同じ名前に）。キーの数が違えば列を増減する
- JSON でないデータやキーが無いデータでも止まらない（センサー列が NULL、元のデータは `content` 列に残る）
- デバイスが UDP / TCP で送っていて Harvest Data が `{"payload":"<Base64>"}` で保存しているときは、プロンプトに「`content` が payload だけなら Base64 を戻した JSON から読む」を足す（本検証の `main.py` の `decode_payload` と同じ。HO1 プロンプトの改訂 8 参照）

---

## プロンプト本文

Google Cloud の Cloud Run functions（Python）で動かす HTTP 関数を、以下の目的・要件・制約に合う形で生成してください。

### 目的

IoT プラットフォーム「SORACOM Harvest Data」に蓄積されたデータを SORACOM API で定期的に取得し、BigQuery のテーブルに追記する。Cloud Scheduler から 1 時間おきに HTTP で呼び出す。

### 要件

**関数の入口**
- `functions-framework` の `@functions_framework.http` を使い、エントリポイント名は `run` にする
- 呼ばれるたびに取り込みを 1 回行い、成功したら追加件数を返す（HTTP 200）。失敗したらログにエラーを出し、レスポンスには詳細を含めず HTTP 500 を返す

**設定（環境変数）**
- `SORACOM_AUTH_KEY_ID` / `SORACOM_AUTH_KEY`: SORACOM の認証キー（Secret Manager から環境変数として渡される）
- `SORACOM_IMSI`: 取得対象の IMSI。複数ならカンマ区切り
- `BQ_TABLE`: 書き込み先テーブル（`プロジェクト.データセット.テーブル` 形式）
- `INITIAL_LOOKBACK_DAYS`: テーブルにその IMSI のデータが無いときに遡る日数（未設定なら 30）

**SORACOM API**
- エンドポイントは日本カバレッジの `https://api.soracom.io/v1`
- `POST /auth` に `authKeyId` と `authKey` を送り、`apiKey` と `token` を受け取る
- データ取得は `GET /data/Subscriber/{IMSI}?from={ミリ秒}&to={ミリ秒}&sort=asc&limit=1000`。ヘッダーに `X-Soracom-API-Key` と `X-Soracom-Token`
- 1,000 件を超える場合は、レスポンスヘッダー `x-soracom-next-key` の値を `last_evaluated_key` に付けて次のページを取る
- データ取得を続けて呼ぶとき（次の IMSI・次のページ）は 1 秒空ける
- HTTP 429（レート制限）のときは、ヘッダー `x-soracom-ratelimit-seconds-before-refresh` の秒数（無ければ 1, 2, 4 秒）待って最大 3 回まで再試行する

**取得期間**
- `to` は現在時刻 + 1 ミリ秒（`to` は境界を含まないため）
- `from` は、テーブル内のその IMSI の最新 `ts` + 1 ミリ秒。データが無ければ現在から `INITIAL_LOOKBACK_DAYS` 日前

**BigQuery への書き込み**
- テーブルの列: `ts`（TIMESTAMP、`time` をミリ秒から変換）、`imsi`（STRING）、`temp` / `humi` / `co2`（FLOAT64、`content` の同名キー。無ければ NULL）、`content`（JSON、元のデータそのまま）、`ingested_at`（TIMESTAMP、取り込み時刻）
- `content` は JSON 文字列なのでパースする。パースできない場合はセンサー列を NULL にし、`content` には `{"raw": "<元の文字列>"}` を入れる
- 取得したデータは、まず一時テーブルに読み込み（load ジョブ）、`MERGE` で本テーブルに追加する。`imsi` と `ts` が同じ行が本テーブルにあれば追加しない
- 一時テーブルは処理の最後に必ず削除する
- テーブル自体は作らない（事前に SQL で作成済み）

**その他**
- 認証キーはログに出さない
- IMSI ごとに、取得件数と追加件数をログに出す
- API や BigQuery がエラーを返したら、ログに出して HTTP 500 を返す（Cloud Scheduler の再試行に任せる）
- 依存ライブラリは `functions-framework`、`requests`、`google-cloud-bigquery` だけにする。`requirements.txt` も出力する

### 補足

- Cloud Run のコンソールで関数を作成し（エディタに貼り付けてデプロイ）、Secret Manager のシークレットを環境変数として渡し、Cloud Scheduler から OIDC トークン付きで 1 時間おきに呼び出す手順も案内してください

---
⚠ 社外配布前に人によるレビューが必要 (公開前にこの行を消す)
