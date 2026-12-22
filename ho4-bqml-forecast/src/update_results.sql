-- HO4 手順 6 (任意): 毎朝のスケジュールクエリに登録する SQL
-- 昨日 1 日分の温度を、それより前の全データを過去として異常検知し、anomaly_results に足す。予測は作り直す
-- 先に手順 4 (create_results.sql / create_view.sql) を流しておくこと
-- 同じ日を 2 回流しても結果が二重にならないよう、昨日の分を消してから入れ直す (スケジュールクエリは正時だと二重に起動することがある)
-- 入力はサンプルデータ `demo_harvest_data`。一度だけ読み込んだ表なので、自動では増えない
-- (毎朝の運用で使うなら、入力を HO3 の funnel_view など、データが増え続ける表にする)

DECLARE target_day DATE DEFAULT DATE_SUB(CURRENT_DATE('Asia/Tokyo'), INTERVAL 1 DAY);
DECLARE day_start TIMESTAMP DEFAULT TIMESTAMP(target_day, 'Asia/Tokyo');
DECLARE day_end TIMESTAMP DEFAULT TIMESTAMP(DATE_ADD(target_day, INTERVAL 1 DAY), 'Asia/Tokyo');

CREATE TEMP TABLE series AS
SELECT 'temp' AS metric, TIMESTAMP_BUCKET(ts, INTERVAL 10 MINUTE) AS ts10, AVG(temperature) AS value
FROM `iot_handson.demo_harvest_data`
WHERE temperature IS NOT NULL
GROUP BY ts10;

-- 1) 昨日の異常検知 (温度)
DELETE FROM `iot_handson.anomaly_results` WHERE target_date = target_day;

FOR m IN (SELECT DISTINCT metric FROM series) DO
  BEGIN
    DECLARE n INT64 DEFAULT (
      SELECT COUNT(*) FROM series
      WHERE metric = m.metric AND ts10 >= day_start AND ts10 < day_end);
    IF n > 0 THEN
      -- target_last_n_points は定数しか書けないので、点の数を埋め込んだ SQL を組み立てて実行する
      EXECUTE IMMEDIATE FORMAT("""
        INSERT INTO `iot_handson.anomaly_results`
        SELECT '%s', time_series_timestamp, time_series_data, is_anomaly, lower_bound, upper_bound,
               anomaly_probability, DATE '%t', CURRENT_TIMESTAMP()
        FROM AI.DETECT_ANOMALIES(
          (SELECT ts10, value FROM series WHERE metric = '%s' AND ts10 < TIMESTAMP('%t')),
          data_col => 'value',
          timestamp_col => 'ts10',
          target_last_n_points => %d,
          anomaly_prob_threshold => 0.95)
      """, m.metric, target_day, m.metric, day_end, n);
    END IF;
  END;
END FOR;

-- 2) 予測を作り直す (次の 24 時間)
CREATE OR REPLACE TABLE `iot_handson.forecast_results` AS
SELECT
  metric,
  forecast_timestamp AS ts,
  forecast_value,
  prediction_interval_lower_bound,
  prediction_interval_upper_bound,
  CURRENT_TIMESTAMP() AS forecast_made_at
FROM AI.FORECAST(
  (SELECT metric, ts10, value FROM series),
  data_col => 'value',
  timestamp_col => 'ts10',
  id_cols => ['metric'],
  horizon => 144
);
