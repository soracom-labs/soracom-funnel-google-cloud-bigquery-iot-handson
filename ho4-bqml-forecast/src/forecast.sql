-- HO4 手順 2 予測: 温度を 10 分平均にして、AI.FORECAST でデータの最後から 24 時間 (144 点) を予測する
-- 入力はサンプルデータ `demo_harvest_data` (data/demo_harvest_data.csv を読み込んだ表。2026-11-07〜12-17 の 40 日分)
-- モデルは作らない。元のテーブルは変えない
WITH temp_10min AS (
  SELECT TIMESTAMP_BUCKET(ts, INTERVAL 10 MINUTE) AS ts10, AVG(temperature) AS temp
  FROM `iot_handson.demo_harvest_data`
  WHERE temperature IS NOT NULL
  GROUP BY ts10
)
SELECT
  FORMAT_TIMESTAMP('%F %R', forecast_timestamp, 'Asia/Tokyo') AS forecast_jst,
  ROUND(forecast_value, 1) AS temp,
  ROUND(prediction_interval_lower_bound, 1) AS lower,
  ROUND(prediction_interval_upper_bound, 1) AS upper
FROM AI.FORECAST(
  (SELECT * FROM temp_10min),
  data_col => 'temp',
  timestamp_col => 'ts10',
  horizon => 144
)
ORDER BY forecast_timestamp
