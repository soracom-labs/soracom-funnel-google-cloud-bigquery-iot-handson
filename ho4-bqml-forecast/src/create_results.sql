-- HO4 手順 4-1: 異常検知と予測を、表に保存する
-- 入力はサンプルデータ `demo_harvest_data` (data/demo_harvest_data.csv を読み込んだ表)
-- AI にかけるのは温度 (temp) だけ。湿度・eCO2 は 1 日の周期が弱く、帯が広がりすぎるので、ダッシュボードでは実測だけを並べる
-- 異常検知は「1 日ずつ判定して積み重ねる」。判定する日 D ごとに:
--   入力 = D の終わり (翌日 0:00 JST) より前のデータすべて
--   判定範囲 = D に入っている点の数 (欠測があると 144 点より少ない)
-- 判定するのは、データの最終日を含む直近 detect_days 日 (1 日ごとに AI 関数を 1 回呼ぶので、日数を増やすと時間がかかる)
-- 結果の表には metric 列 ('temp') を持たせる。グラフ用ビューで実測 (3 項目) と項目名でつなぐため
-- 作るもの: iot_handson.anomaly_results / iot_handson.forecast_results (流し直すと作り直す)

DECLARE detect_days INT64 DEFAULT 7;

CREATE TEMP TABLE series AS
SELECT 'temp' AS metric, TIMESTAMP_BUCKET(ts, INTERVAL 10 MINUTE) AS ts10, AVG(temperature) AS value
FROM `iot_handson.demo_harvest_data`
WHERE temperature IS NOT NULL
GROUP BY ts10;

-- 1) 異常検知 (1 日ずつ)
CREATE OR REPLACE TABLE `iot_handson.anomaly_results` (
  metric STRING,            -- 'temp'
  ts TIMESTAMP,             -- 10 分ごとの時刻
  value FLOAT64,            -- 10 分平均
  is_anomaly BOOL,
  lower_bound FLOAT64,      -- 「ふだんの範囲」の下限
  upper_bound FLOAT64,      -- 「ふだんの範囲」の上限
  anomaly_probability FLOAT64,
  target_date DATE,         -- 判定した日 (日本時間)
  detected_at TIMESTAMP     -- 判定を流した時刻
);

FOR m IN (SELECT DISTINCT metric FROM series) DO
  FOR d IN (
    SELECT day FROM UNNEST(GENERATE_DATE_ARRAY(
      (SELECT DATE_SUB(DATE(MAX(ts10), 'Asia/Tokyo'), INTERVAL detect_days - 1 DAY) FROM series),
      (SELECT DATE(MAX(ts10), 'Asia/Tokyo') FROM series))) AS day
  ) DO
    BEGIN
      DECLARE day_start TIMESTAMP DEFAULT TIMESTAMP(d.day, 'Asia/Tokyo');
      DECLARE day_end TIMESTAMP DEFAULT TIMESTAMP(DATE_ADD(d.day, INTERVAL 1 DAY), 'Asia/Tokyo');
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
        """, m.metric, d.day, m.metric, day_end, n);
      END IF;
    END;
  END FOR;
END FOR;

-- 2) 予測: 全期間から次の 24 時間 (144 点)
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
