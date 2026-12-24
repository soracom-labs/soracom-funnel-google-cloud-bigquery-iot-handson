# HO4：BigQuery の AI 関数で予測・異常検知し、Data Studio に帯を載せる

![HO4 の構成図](images/HO4_arch_diagram.png)

## このハンズオンでやること
BigQuery に貯めたセンサーデータを、SQL だけで「予測」と「異常検知」にかけます。使うのは BigQuery の AI 関数 `AI.FORECAST` と `AI.DETECT_ANOMALIES` です。どちらも、Google の事前学習済み時系列モデル TimesFM をその場で使います。モデルを作ったり学習させたりする必要はありません。

結果は Data Studio で、実測の線に「ふだんの範囲」の灰色の帯、異常な点 (赤)、24 時間先までの予測 (破線)、今の位置 (縦線) を重ねて見せます。

```
BigQuery (demo_harvest_data)
  → AI.FORECAST / AI.DETECT_ANOMALIES (TimesFM)
  → 結果の表 (anomaly_results / forecast_results)
  → グラフ用ビュー (anomaly_dashboard_view)
  → Data Studio
```

- AI にかけるのは温度だけです。湿度と eCO2 は実測の線だけ並べます (理由は手順 5-4)
- 手順 0〜5 が本編、手順 6 (毎朝の自動更新) は任意です

使う名前は次のとおりです。

| もの | 名前 | 作る手順 |
|---|---|---|
| 入力 (サンプルデータ) | `iot_handson.demo_harvest_data` | 0 |
| 異常検知の結果 (表) | `iot_handson.anomaly_results` | 4-1 |
| 予測の結果 (表) | `iot_handson.forecast_results` | 4-1 |
| グラフ用ビュー | `iot_handson.anomaly_dashboard_view` | 4-2 |
| Data Studio レポート | `iot-handson-anomaly-dashboard` | 5 |
| スケジュールクエリ (任意) | `iot-handson-anomaly-daily` | 6 |

使う SQL は次のとおりです。どれも BigQuery Studio に貼って [実行] するだけです。

| 手順 | ファイル | 中身 | 作るもの |
|---|---|---|---|
| 2 | [src/forecast.sql](src/forecast.sql) | 温度の次の 24 時間を予測する | なし (結果を見るだけ) |
| 3 | [src/detect_spike.sql](src/detect_spike.sql) | 温度の 1 点を 35 ℃ に差し替えて、異常として見つかるか試す | なし (結果を見るだけ) |
| 4-1 | [src/create_results.sql](src/create_results.sql) | 温度の異常検知 (直近 7 日を 1 日ずつ) と予測を表に保存する | `anomaly_results` / `forecast_results` |
| 4-2 | [src/create_view.sql](src/create_view.sql) | 実測 (温度・湿度・eCO2)・帯・異常点・予測を 1 本の時間軸に並べる | `anomaly_dashboard_view` |
| 6 (任意) | [src/update_results.sql](src/update_results.sql) | 昨日分の異常検知を足し、予測を作り直す | なし (4-1 の表を更新する) |

## 手順 0：サンプルデータを読み込む
HO3 までに貯めた自分のデータでも試せます。ただ、予測と異常検知は **1 日の周期 (季節性) がはっきりしたデータ**ほどきれいに出ます。このハンズオンでは、室内の環境センサーの 40 日分のデータ ([data/demo_harvest_data.csv](data/demo_harvest_data.csv)) を使います。

| 列 | 中身 |
|---|---|
| `ts` | 時刻 (UTC、1 分間隔、2026-11-07〜12-17) |
| `temperature` | 温度 (℃) |
| `humidity` | 湿度 (%) |
| `eco2` | eCO2 (ppm)。センサーが推定した CO2 濃度 |

HO4 から始める場合は、先にトップの README の「[HO1 以外から始める場合の準備](../README.md#ho1-以外から始める場合の準備)」のうち、Google Cloud 側 (プロジェクト、BigQuery API、データセット `iot_handson`) を済ませてください。デバイスと SORACOM 側の準備は要りません。

1. CSV をダウンロードする
2. BigQuery Studio のエクスプローラで、データセット `iot_handson` の [⋮] > [テーブルを作成]
   - ソース: [アップロード]、ファイル形式: [CSV]、ファイル: ダウンロードした CSV
   - テーブル: `demo_harvest_data`
   - スキーマ: [テキストとして編集] をオンにして `ts:TIMESTAMP,temperature:FLOAT,humidity:FLOAT,eco2:FLOAT`
   - [詳細オプション] > スキップするヘッダー行: `1`
3. [テーブルを作成]

コマンドで読み込む場合は次のとおりです。

```bash
bq load --source_format=CSV --skip_leading_rows=1 \
  iot_handson.demo_harvest_data demo_harvest_data.csv \
  ts:TIMESTAMP,temperature:FLOAT,humidity:FLOAT,eco2:FLOAT
```

確かめ方: 次を実行し、58,539 行あれば OK です。

```sql
SELECT MIN(ts) AS first, MAX(ts) AS last, COUNT(*) AS n
FROM `iot_handson.demo_harvest_data`
```

> 自分のデータで試すときは、各 SQL の `demo_harvest_data` と列名 (`temperature` など) を、HO3 の `funnel_view` と列名 (`temp` など) に置き換えます。HO2 の `harvest_data` も列名は `funnel_view` と同じ (`ts` / `temp` / `humi` / `co2`) なので、同じように置き換えられます。1 週間以上たまっていることが目安です。

## 手順 1：BigQuery Studio を開く
[BigQuery] > [BigQuery Studio] > [+] (新しいクエリ)
- 処理ロケーションは自動 (データセットが東京なので東京で動く)

## 手順 2：予測してみる (このままいくとこうなる)
[src/forecast.sql](src/forecast.sql) を貼って実行します (数秒)。
- 1 分ごとの温度を 10 分ごとの平均にまとめ、`AI.FORECAST` で、データの最後 (2026-12-17 19:10 JST) から 24 時間 (144 点) を予測する
- 結果の列: `forecast_jst` (日本時間)、`temp` (予測値)、`lower` / `upper` (予測区間。95% の確率でこの範囲に入る)
- 先の時刻ほど `lower`〜`upper` が広がる

![予測の結果](images/01_bq_forecast_result.png)

## 手順 3：異常検知してみる (いつもと違う)
[src/detect_spike.sql](src/detect_spike.sql) を貼って実行します (数秒)。
- 最新から 6 つ前の 10 分 (12-17 18:20) だけ、クエリの中で温度を 35 ℃ に差し替える。**元のテーブルは変えない**
- 直近 12 時間 (72 点) を判定し、それより前を「ふだんの様子」として使う
- 見るところ: 差し替えた行が `is_anomaly = true`、`prob` (異常の確率) が 1.0。ほかの行は `lower`〜`upper` に入っていれば false
- 実データの行が true になることもある (17:40・17:50 の 23.0〜23.2 ℃ が帯の上限をわずかに超える)。しきい値 0.95 は「95% の範囲の外」なので、何もなくても時々出る
- 判定範囲 (`target_last_n_points`) を長くするほど、先の時刻の帯が広がる (7 日まとめて判定すると、温度の帯の幅は 3.3 ℃ から 20.8 ℃ まで広がった)

![異常検知の結果](images/03_bq_detect_spike_result.png)

## 手順 4：結果を表に保存して、グラフ用ビューを作る
手順 2・3 は結果を見るだけでした。ここでは同じ AI 関数の結果を表に保存し、Data Studio から読めるようにします。AI 関数はビューに入れません。ビューに入れると、Data Studio を開くたびに AI が走るためです。

### 4-1. 異常検知と予測の結果を表に保存する
[src/create_results.sql](src/create_results.sql) を貼って実行します (1 分ほど)。
1. 温度を 10 分平均にする
2. 直近 7 日 (12-11〜12-17) の異常検知を **1 日ずつ** 行う。日 D は「D より前のデータすべて」を過去として、D の点を判定する。毎朝「昨日の分」を判定する運用と同じ結果になる (日数は先頭の `detect_days` で変えられる)
3. 次の 24 時間を予測する

- 終わると結果の欄が [すべての結果] になり、ジョブ ステータス SUCCESS と出る
- 流し直すと表を作り直す (前の結果は消える)

![実行が終わった画面](images/04_bq_create_results_sql.png)

確かめ方: 次を実行し、12-11〜12-17 の 7 日分、1 日 144 行 (最終日 12-17 は 116 行) あれば OK です。異常の数は 1 / 14 / 28 / 9 / 71 / 0 / 5 になります。

```sql
SELECT metric, target_date, COUNT(*) AS n, COUNTIF(is_anomaly) AS anomalies
FROM `iot_handson.anomaly_results`
GROUP BY metric, target_date ORDER BY metric, target_date
```

### 4-2. グラフ用ビューを作る
[src/create_view.sql](src/create_view.sql) を貼って実行します (数秒。1 回だけ。4-1 を流し直してもビューはそのまま使える)。

| 列 | 中身 | Data Studio での使い方 |
|---|---|---|
| `metric` | `temp` (温度) / `humi` (湿度) / `co2` (eCO2) | グラフごとにフィルタで 1 つに絞る。帯・異常点・予測が入るのは `temp` だけ |
| `ts_jst` | 日本時間 (10 分刻み) | ディメンション |
| `value` | 実測 | 実線 |
| `normal_lower` / `normal_upper` | 異常検知の「ふだんの範囲」 | 灰色の帯 |
| `anomaly_value` | 異常のときだけ実測値 | 赤い点 |
| `forecast_value` | 予測 | 破線 |
| `forecast_lower` / `forecast_upper` | 予測区間 | 予測の帯 |
| `now_marker` | 予測の起点 (= 今) の 1 行だけ値がある | 棒にして NOW の縦線 |

![ビューができた画面](images/06_bq_create_view_result.png)

## 手順 5：Data Studio でグラフに帯を載せる
### 5-1. レポートを作り、データソースを追加する
1. Data Studio > [作成] > [レポート]。レポート名を `iot-handson-anomaly-dashboard` にする
2. [データのレポートへの追加] > [BigQuery] > 自分のプロジェクト > `iot_handson` > `anomaly_dashboard_view` > [追加]
3. [リソース] > [追加済みのデータソースの管理] > `anomaly_dashboard_view` の [編集]
   - `ts_jst` のタイプを **[日付と時刻] > [日付、時、分]** にする (秒単位のままだと「行数が多すぎます」で表示されない)
   - 数値の列の [集計] を **[平均値]** にする (合計のままだと値が何倍にもなる)
   - [データの更新頻度] を 12 時間より短くする (BigQuery を作り直してもグラフが変わらないのを防ぐ)
   - [データの認証情報] は「オーナーの認証情報」(既定) のままにすると、閲覧者に BigQuery の権限を付けずに共有できる (トップの README の「可視化と共有について」)

![データソースの設定](images/07_datastudio_field-settings.png)

### 5-2. 温度の時系列グラフを置く
[グラフを追加] > [時系列グラフ]。[設定] タブで次のようにします。

| 項目 | 設定 |
|---|---|
| ディメンション | `ts_jst` (1 日に 1 点しか出ないときは、左のカレンダーアイコン > [日付、時、分]) |
| 指標 | `value`、`anomaly_value`、`forecast_value`、`now_marker` の 4 本。集計はすべて [平均値] |
| フィルタ | [含める] `metric` [次と等しい] `temp` |
| 期間 | 2026-12-11〜2026-12-18 (異常検知した 7 日と、その先 24 時間の予測) |
| [クロスフィルタリング] | オフ (オンだと、クリックしたときにほかのグラフにもフィルタがかかる) |

- 帯の 4 列 (`normal_*` / `forecast_lower` / `forecast_upper`) は**指標に入れません**。5-3 の [区間を追加] の中でだけ選びます。指標に入れると線としても描かれます
- **[スタイル] タブの [欠落データ] をすぐ [線形補間] にします**。既定の [ゼロとして扱う] だと、値のない行 (予測の時間帯の実測など) が 0 になり、軸から塗りつぶしたような山になります。[線の区切り] にすると帯が消えます

![指標とフィルタの設定](images/07_datastudio_filter-by-metric.png)

### 5-3. 見た目を整える ([スタイル] タブ)
| 何を | どこで | 設定 |
|---|---|---|
| 灰色の帯 (ふだんの範囲) | [間隔] の [区間を追加] | タイプ [面の区間]、モード [上限と下限]、[区間の最上位の指標] `normal_upper`、[区間の最下位の指標] `normal_lower`、色 薄いグレー |
| 予測の帯 | もう一度 [区間を追加] | 同じく [面の区間]・[上限と下限]、最上位 `forecast_upper`、最下位 `forecast_lower` |
| 赤い点だけ | 系列 `anomaly_value` | 色 赤、線の太さ 0、[ポイントを表示] オン |
| 予測の破線 | 系列 `forecast_value` | [線のスタイル] 破線、色 オレンジ |
| NOW の縦線 | 系列 `now_marker` | 系列のタイプ [棒グラフ]、色 濃いグレー |

- 区間の色は、区間を複数作っても 1 色しか選べません。NOW の縦線より右の帯が予測の帯です
- NOW の縦線は参照線では作れない (日時の絶対指定しかできない) ので、`now_marker` を棒にして代わりにしています

![帯・異常点・予測・NOW がそろった温度のグラフ](images/09_datastudio_temp-chart.png)

### 5-4. 湿度と eCO2 のグラフを足す
温度のグラフをコピーして貼り、フィルタの値を `humi` / `co2` に変えます。
- 湿度・eCO2 は実測の線だけが出ます。空の系列と区間は消してかまいません
- AI を温度だけにした理由: 湿度・eCO2 は 1 日の周期が弱く、試すと帯の幅が eCO2 で 2,000 ppm 以上、湿度で 13〜18 % と広がり、「ふだんの形」を描けませんでした

![温度・湿度・eCO2 が並んだダッシュボード](images/10_datastudio_dashboard.png)

### グラフの見方
- 灰色の帯は「この時間ならこのくらい」という範囲。帯の外に出た点が赤
- 帯は 0:00 ごとに段差になる。日ごとに判定し直しているため (毎朝の運用と同じ見え方)
- 帯の形は 1 日の温度の上がり下がりに沿う (1 日の周期を TimesFM が拾っている)
- 12-15 の午後〜夜はいつもより 1〜2 ℃ 低く、71 点が赤になる

## 手順 6 (任意)：毎朝自動で更新する
[src/update_results.sql](src/update_results.sql) をスケジュールクエリに登録します。昨日 1 日分を異常検知して `anomaly_results` に足し、予測を作り直します。

1. BigQuery Studio で `update_results.sql` を貼る > [スケジュール] > [スケジュールされたクエリを作成]
   - 名前: `iot-handson-anomaly-daily`
   - 繰り返し: 毎日 7:03 (日本時間)。正時は二重に起動することがあるので少しずらす
   - 宛先テーブル: 設定しない (SQL の中で書き込むため)
   - 失敗時のメール通知: オン
2. 今すぐ 1 回流して確かめる
   - スケジュールされたクエリの一覧は `https://console.cloud.google.com/bigquery/scheduled-queries?project=<PROJECT_ID>` で開ける (2026 年 12 月時点、BigQuery のナビゲーションからはたどりにくい)
   - `iot-handson-anomaly-daily` を開き、[バックフィルのスケジュール構成] から 1 回だけ今すぐ流す ([編集] は設定の変更で、実行はされない)
   - `forecast_results` の `forecast_made_at` が今の時刻 (UTC) になっていれば成功

![スケジュールクエリの設定](images/11_bq_scheduled_query_setting.png)

- 同じ日を 2 回流しても二重にならない (昨日の分を消してから入れ直す)
- サンプルデータは一度だけ読み込んだ表なので、昨日の分の異常検知は 0 行になる。毎朝の運用では、入力をデータが増え続ける表 (HO3 の `funnel_view` など) にする
- 本番では、実行するアカウントをサービスアカウントにする (自分のアカウントだと、権限が変わったときに止まる)

## 本検証の結果
| 確認したこと | 結果 |
|---|---|
| 予測 (手順 2) | 144 点。12-17 19:20 の予測は 22.6 ℃ (区間 22.3〜22.8 ℃) |
| 異常検知 (手順 3) | 35 ℃ に差し替えた点を確率 1.0 で異常と判定 (帯 18.6〜22.7 ℃) |
| 結果の保存 (手順 4-1) | 約 1 分。7 日分で異常 128 点 |
| スケジュールクエリ (手順 6) | AI 関数とスクリプト (FOR / EXECUTE IMMEDIATE) もスケジュールクエリで動いた |
| 費用 (2026-12-07〜22) | AI 関数を含むクエリの課金対象は約 4.1 GB (約 240 ジョブ、無料枠の約 0.4%)。スケジュールクエリは 1 回あたり約 10 MB |

## 費用と片付け
- 費用の要素: BigQuery のクエリ (処理したデータ量)。AI 関数も、既定のモデル (TimesFM 2.5) なら通常のクエリと同じ料金体系で、無料枠 (毎月 1 TiB) の対象です。1 クエリあたり最低 10 MB が課金されます。TimesFM 3.0 (Preview) を指定した場合だけ、トークン単位の料金が上乗せされます。最新の料金は [BigQuery の料金](https://cloud.google.com/bigquery/pricing) で確認してください。Data Studio はグラフの表示・更新のたびにビューへのクエリが走ります
- 片付け: Data Studio のレポート → スケジュールクエリ `iot-handson-anomaly-daily` → 表とビュー

```sql
DROP VIEW `iot_handson.anomaly_dashboard_view`;
DROP TABLE `iot_handson.anomaly_results`;
DROP TABLE `iot_handson.forecast_results`;
DROP TABLE `iot_handson.demo_harvest_data`;
```

## この先へ
異常を見つけられるようになりました。次の一歩は、見つけたことを人に知らせることです。`anomaly_results` に異常が入ったら、Pub/Sub と Cloud Run functions でチャットに通知したり、CRM に記録したりできます。
