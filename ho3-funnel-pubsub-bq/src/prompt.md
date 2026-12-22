# ビュー作成 SQL の生成プロンプト（HO3）

元ブログ草稿の「SQL 文の書き方が分からない場合」を、そのまま貼れる形にしたもの。
`src/sample_row.sql` を実行し、結果の `data` と `attributes` を末尾に貼ってから AI に渡す（識別子はダミー値に置き換え済み）。
ハンズオンの手順 (README の「ビューを作る」) では、下の「Gemini in BigQuery 用 (英語)」を使う。SQL 生成ツールは英語のプロンプトだけに対応しているため (2026-12-07 公式ドキュメントで確認)。日本語版は gemini.google.com など、ほかのチャット AI に渡すとき用に残す。

---

## プロンプト本文

BigQuery のビューを作る SQL を書いてください。

### 前提
- テーブル: `<プロジェクトID>.iot_handson.funnel_messages`（ロケーション asia-northeast1）
- Pub/Sub の BigQuery サブスクリプション（スキーマを使用しない、メタデータを書き込む）が書き込んでいる
- 列: `subscription_name` STRING、`message_id` STRING、`publish_time` TIMESTAMP、`data` JSON、`attributes` JSON
- `data` はデバイスが送ったデータ本体、`attributes` は SORACOM Funnel が付けた属性

### 作りたいビュー
- 名前: `<プロジェクトID>.iot_handson.funnel_view`（`CREATE OR REPLACE VIEW`）
- 列
  - `ts`: `attributes` の `timestamp`（UNIX ミリ秒の文字列）を TIMESTAMP に変換
  - `ts_jst`: `ts` を日本時間の DATETIME にしたもの
  - `imsi`、`sim_id`: `attributes` の `imsi`、`simId`
  - `data` の各キーを 1 列ずつ。数値は FLOAT64。変換できない値はエラーにせず NULL（`SAFE_CAST`）
  - `publish_time`、`message_id` もそのまま残す
- 列名は上に書いたとおり小文字にする（`temp` を `TEMP` などにしない）
- 同じ `message_id` の行が 2 行以上あれば 1 行だけ残す（`QUALIFY ROW_NUMBER()`）
- SQL には日本語で短いコメントを付ける

### 実際のデータ（1 行分）
```
data: <ここに貼る>
attributes: <ここに貼る>
```

---

## Gemini in BigQuery 用（英語）

BigQuery Studio の SQL 生成ツールにそのまま貼る。**キーが違うデバイスでは**、`Example data` の行・`temp, humi, co2` の行・列名一覧の 3 か所を `sample_row.sql` で確かめた自分のキーに置き換える。`data` のキー (temp・humi・co2・binaryParserEnabled) はプロンプトに書いてあるので、`sample_row.sql` の結果を貼らなくてよい。
列名を小文字にする指示を入れても、Gemini は `AS TEMP` と大文字で返した (2026-12-07、2 回)。承認前に手で `temp` に直す。
Gemini はテーブルのメタデータ (列名・型) は読めるが、JSON 列の中のキーまでは分からないため、キーを明記している。

```
Write a BigQuery SQL statement: CREATE OR REPLACE VIEW `iot_handson.funnel_view` AS a SELECT from `iot_handson.funnel_messages`.
The table is written by a Pub/Sub BigQuery subscription. Columns: subscription_name STRING, message_id STRING, publish_time TIMESTAMP, data JSON, attributes JSON.
Example data: {"temp":25.5,"humi":52.5,"co2":797,"binaryParserEnabled":true}
Example attributes: {"imsi":"999990000000000","simId":"8900000000000000000","timestamp":"1796614489106","sourceProtocol":"udp"}
View columns:
- ts: attributes.timestamp (Unix epoch milliseconds as a string) converted to TIMESTAMP
- ts_jst: ts as DATETIME in Asia/Tokyo
- imsi, sim_id: attributes.imsi and attributes.simId as STRING
- temp, humi, co2: from data, as FLOAT64 using SAFE_CAST so bad values become NULL
- Do not include data.binaryParserEnabled
- publish_time, message_id as they are
Use these column aliases exactly as written, in lowercase: ts, ts_jst, imsi, sim_id, temp, humi, co2, publish_time, message_id.
If several rows have the same message_id, keep only one (QUALIFY ROW_NUMBER()).
Add short comments in Japanese.
```

---
⚠ 社外配布前に人によるレビューが必要 (公開前にこの行を消す)
