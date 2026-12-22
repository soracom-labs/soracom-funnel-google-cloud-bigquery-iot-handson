-- HO4 手順 3 異常検知: 最新から 6 つ前の 10 分枠 (約 1 時間前) だけ温度を 35 ℃ に差し替えて、
-- AI.DETECT_ANOMALIES が異常として見つけるかを確かめる。元のテーブルは変えない
-- 入力はサンプルデータ `demo_harvest_data`
WITH temp_10min AS (
  SELECT TIMESTAMP_BUCKET(ts, INTERVAL 10 MINUTE) AS ts10, AVG(temperature) AS temp
  FROM `iot_handson.demo_harvest_data`
  WHERE temperature IS NOT NULL
  GROUP BY ts10
),
with_spike AS (
  SELECT ts10,
    IF(ROW_NUMBER() OVER (ORDER BY ts10 DESC) = 6, 35, temp) AS temp
  FROM temp_10min
)
SELECT
  FORMAT_TIMESTAMP('%F %R', time_series_timestamp, 'Asia/Tokyo') AS ts_jst,
  ROUND(time_series_data, 1) AS temp,
  is_anomaly,
  ROUND(lower_bound, 1) AS lower,
  ROUND(upper_bound, 1) AS upper,
  ROUND(anomaly_probability, 3) AS prob
FROM AI.DETECT_ANOMALIES(
  (SELECT * FROM with_spike),
  data_col => 'temp',
  timestamp_col => 'ts10',
  target_last_n_points => 72  -- 直近 12 時間。判定範囲を長くするほど、先の時刻の帯が広がる
)
ORDER BY time_series_timestamp DESC
LIMIT 10
