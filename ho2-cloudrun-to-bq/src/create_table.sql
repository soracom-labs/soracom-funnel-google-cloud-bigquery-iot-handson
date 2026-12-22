-- HO2: Harvest Data を入れる BigQuery のデータセットとテーブル
-- BigQuery の [クエリ] 画面に貼り付けて実行する（データセット iot_handson は今のプロジェクトに作られる）
-- 注意: 先に [クエリ設定] > [詳細オプション] > [データのロケーション] を asia-northeast1 にする
--       （既定の US のまま実行すると「Location ... is not consistent with current execution region US」になる）

-- データセット（テーブルを入れる「フォルダ」のようなもの）。保存場所は東京
CREATE SCHEMA IF NOT EXISTS `iot_handson`
OPTIONS (location = 'asia-northeast1');

-- テーブル（列の名前と型を決めた表）
CREATE TABLE IF NOT EXISTS `iot_handson.harvest_data` (
  ts          TIMESTAMP NOT NULL OPTIONS (description = 'SORACOM が受信した時刻'),
  imsi        STRING    NOT NULL OPTIONS (description = 'データを送った SIM の IMSI'),
  temp        FLOAT64            OPTIONS (description = '温度 (℃)'),
  humi        FLOAT64            OPTIONS (description = '湿度 (%)'),
  co2         FLOAT64            OPTIONS (description = 'CO2 濃度 (ppm)'),
  content     JSON               OPTIONS (description = 'デバイスが送った元のデータ（そのまま）'),
  ingested_at TIMESTAMP          OPTIONS (description = 'BigQuery に取り込んだ時刻')
)
-- 日付ごとに棚を分ける（期間を絞ったクエリが安く速くなる）
PARTITION BY DATE(ts)
-- 同じ SIM のデータを近くに並べる（SIM で絞ったクエリが速くなる）
CLUSTER BY imsi
OPTIONS (description = 'SORACOM Harvest Data から Cloud Run jobs で取り込んだセンサーデータ');
