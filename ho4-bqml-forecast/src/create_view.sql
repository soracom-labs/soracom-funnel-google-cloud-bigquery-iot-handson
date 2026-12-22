-- HO4 手順 4-2: Data Studio が読むグラフ用ビューを作る (1 回だけ。結果の表を作り直してもビューはそのまま使える)
-- 実測・異常検知の帯・異常点・予測線と予測区間・NOW を、1 本の時間軸 (日本時間) に縦長で並べる
-- Data Studio ではグラフごとに metric でフィルタする
-- now_marker: 予測の起点にだけ値を持つ列。棒の系列にすると NOW の縦線に見える (基準線では「現在」を指定できないため)
-- 入力はサンプルデータ `demo_harvest_data`。実測は温度 (temp)・湿度 (humi)・eCO2 (co2) の 3 項目。帯・異常点・予測は温度だけ
-- 作るもの: iot_handson.anomaly_dashboard_view

CREATE OR REPLACE VIEW `iot_handson.anomaly_dashboard_view` AS
WITH bucketed AS (
  SELECT
    TIMESTAMP_BUCKET(ts, INTERVAL 10 MINUTE) AS ts,
    AVG(temperature) AS temp, AVG(humidity) AS humi, AVG(eco2) AS co2
  FROM `iot_handson.demo_harvest_data`
  GROUP BY 1
),
actual AS (
  SELECT x.metric, ts, x.value
  FROM bucketed, UNNEST([
    STRUCT('temp' AS metric, temp AS value), ('humi', humi), ('co2', co2)
  ]) AS x
  WHERE x.value IS NOT NULL
),
joined AS (
  SELECT
    metric,
    ts,
    COALESCE(d.value, a.value) AS value,
    d.lower_bound, d.upper_bound, d.is_anomaly,
    f.forecast_value, f.prediction_interval_lower_bound, f.prediction_interval_upper_bound
  FROM actual AS a
  FULL OUTER JOIN `iot_handson.anomaly_results` AS d USING (metric, ts)
  FULL OUTER JOIN `iot_handson.forecast_results` AS f USING (metric, ts)
)
SELECT
  metric,
  DATETIME(ts, 'Asia/Tokyo') AS ts_jst,
  ROUND(value, 1) AS value,                                        -- 実測 (実線)
  ROUND(lower_bound, 1) AS normal_lower,                           -- 異常検知の帯 (下)
  ROUND(upper_bound, 1) AS normal_upper,                           -- 異常検知の帯 (上)
  IF(is_anomaly, ROUND(value, 1), NULL) AS anomaly_value,          -- 異常点だけ (赤い点)
  ROUND(forecast_value, 1) AS forecast_value,                      -- 予測 (点線)
  ROUND(prediction_interval_lower_bound, 1) AS forecast_lower,     -- 予測区間 (下)
  ROUND(prediction_interval_upper_bound, 1) AS forecast_upper,     -- 予測区間 (上)
  IF(ts = MIN(IF(forecast_value IS NOT NULL, ts, NULL)) OVER (PARTITION BY metric),
     ROUND(MAX(IF(upper_bound IS NOT NULL OR forecast_value IS NOT NULL,   -- 高さは判定した期間と予測の範囲だけで決める
                  GREATEST(IFNULL(value, 0), IFNULL(upper_bound, 0), IFNULL(prediction_interval_upper_bound, 0)),
                  NULL)) OVER (PARTITION BY metric), 1),
     NULL) AS now_marker                                           -- NOW の縦線 (棒で表示)
FROM joined;
