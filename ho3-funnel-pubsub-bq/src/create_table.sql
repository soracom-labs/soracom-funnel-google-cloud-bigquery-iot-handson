-- HO3: Pub/Sub の BigQuery サブスクリプションが書き込むテーブル
-- ロケーションの設定は不要（既存データセット iot_handson を参照するので自動で asia-northeast1 になる）
-- データセット iot_handson は HO2 で作成済み（無ければ HO2 の create_table.sql の CREATE SCHEMA を先に実行）
--
-- 列は「スキーマを使用しない」+「メタデータを書き込む」の BigQuery サブスクリプションが書く 5 列
--   data       : デバイスが送ったデータ本体（例: {"temp":21.3,"humi":40,"co2":612,...}）
--   attributes : Funnel が付ける属性（imsi, simId, timestamp, sourceProtocol など）
-- 日ごとに区切って保存する（パーティション）ので、期間を絞ったクエリは読む量＝料金が減る

CREATE TABLE IF NOT EXISTS `iot_handson.funnel_messages` (
  subscription_name STRING    OPTIONS (description = 'Pub/Sub のサブスクリプション名'),
  message_id        STRING    OPTIONS (description = 'Pub/Sub のメッセージ ID（重複の見分けに使う）'),
  publish_time      TIMESTAMP OPTIONS (description = 'Pub/Sub が受け取った時刻 (UTC)'),
  data              JSON      OPTIONS (description = 'デバイスが送ったデータ本体'),
  attributes        JSON      OPTIONS (description = 'Funnel が付けた属性（imsi, simId, timestamp など）')
)
PARTITION BY DATE(publish_time)
OPTIONS (description = 'HO3: SORACOM Funnel → Pub/Sub → BigQuery サブスクリプション');
