-- HO3 手順 7: AI に渡すサンプルを 1 行取り出す
-- imsi・simId・operatorId はダミー値に置き換えてから出す（AI に本物の識別子を渡さない）
-- 結果の data と attributes のセルをそれぞれコピーして、prompt.md の末尾に貼る

SELECT
  TO_JSON_STRING(data) AS data,
  TO_JSON_STRING(JSON_SET(attributes,
    '$.imsi', '999990000000000',
    '$.simId', '8900000000000000000',
    '$.operatorId', 'OP0000000000')) AS attributes
FROM `iot_handson.funnel_messages`
WHERE publish_time >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY)  -- 直近 1 日だけ読む（パーティションで読む量が減る）
ORDER BY publish_time DESC
LIMIT 1;
