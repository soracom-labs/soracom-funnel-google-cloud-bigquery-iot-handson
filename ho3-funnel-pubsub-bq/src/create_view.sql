-- HO3: スプレッドシート / Data Studio から使うビュー（列に展開した「見るための表」）
-- ロケーションの設定は不要（参照先のテーブルから自動で asia-northeast1 になる）
-- data の中身（temp / humi / co2）は自分のデバイスに合わせて変える。分からなければ src/prompt.md で AI に作らせる
--
-- ポイント
--   ts      : Funnel がデータを処理した時刻（attributes.timestamp、UNIX ミリ秒）
--   ts_jst  : 日本時間。Connected Sheets は TIMESTAMP を UTC で表示するため、人が見る用に用意する
--   QUALIFY : BigQuery サブスクリプションは「少なくとも 1 回」届ける仕組みで、まれに同じメッセージが 2 回入る。
--             message_id が同じ行は 1 行だけ残す

CREATE OR REPLACE VIEW `iot_handson.funnel_view` AS
SELECT
  TIMESTAMP_MILLIS(SAFE_CAST(JSON_VALUE(attributes, '$.timestamp') AS INT64)) AS ts,
  DATETIME(TIMESTAMP_MILLIS(SAFE_CAST(JSON_VALUE(attributes, '$.timestamp') AS INT64)), 'Asia/Tokyo') AS ts_jst,
  JSON_VALUE(attributes, '$.imsi')  AS imsi,
  JSON_VALUE(attributes, '$.simId') AS sim_id,
  SAFE_CAST(JSON_VALUE(data, '$.temp') AS FLOAT64) AS temp,
  SAFE_CAST(JSON_VALUE(data, '$.humi') AS FLOAT64) AS humi,
  SAFE_CAST(JSON_VALUE(data, '$.co2')  AS FLOAT64) AS co2,
  publish_time,
  message_id
FROM `iot_handson.funnel_messages`
QUALIFY ROW_NUMBER() OVER (PARTITION BY message_id ORDER BY publish_time) = 1;
