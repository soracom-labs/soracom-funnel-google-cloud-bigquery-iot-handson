# HO2：SORACOM Harvest のデータを Cloud Run で BigQuery に取り込む

![HO2 の構成図](images/HO2_arch_diagram.png)

## このハンズオンでやること
HO1 と同じ「SORACOM API で取りに行く」方式のまま、置き場所を BigQuery に移します。BigQuery は、大量のデータを SQL で集計できる Google Cloud のデータ分析基盤です。

- Cloud Scheduler が 1 時間おきに Cloud Run functions を呼び、取得したデータを BigQuery に追記する
- 同じデータを 2 回入れないよう、取り込み時に突き合わせる
- SORACOM の認証キーは Secret Manager (パスワードなどの秘密の保管庫) に置く

| | HO1 (GAS) | HO2 (Cloud Run functions) |
|---|---|---|
| 実行のしかた | 時間主導型トリガー | Cloud Scheduler が 1 時間おきに HTTP で呼ぶ (認証必須) |
| 書き込み先 | スプレッドシート | BigQuery のテーブル |
| 重複の排除 | シート末尾 50 行と突き合わせ | 一時テーブルに入れてから MERGE (同じ IMSI・同じ時刻の行は足さない) |
| 認証キーの置き場所 | スクリプト プロパティ | Secret Manager |
| 列の決め方 | 受信したキーに合わせて自動で増える | 決めた列 (temp / humi / co2) と、元のデータをそのまま入れる列 |

## 手順 1：API を有効にする
[API とサービス] > [ライブラリ] で次の 2 つを検索して [有効にする] を押します。
- Cloud Scheduler API
- Secret Manager API

![API の有効化](images/01_api_enable_cloudscheduler.png)

## 手順 2：BigQuery にデータセットとテーブルを作る
データセットはテーブルを入れるフォルダのようなもの、テーブルは「列の名前と型を決めた表」です。下の SQL のとおりに作れば OK です。

1. [BigQuery] > [BigQuery Studio] を開き、新しいクエリタブを開く
2. **先に [クエリ設定] > [詳細オプション] > [データのロケーション] を `asia-northeast1` にする**。既定の US のままだと `Location specified in query asia-northeast1 is not consistent with current execution region US` で失敗します
3. 下の SQL を貼り付けて [実行]
4. 左のエクスプローラで `iot_handson` > `harvest_data` を開き、[スキーマ] タブ (列の名前と型の一覧) を確認する

- テーブルを作る SQL (create_table.sql): [src/create_table.sql](src/create_table.sql)

- **自分のデバイスのキーが temp / humi / co2 でないとき**: SQL の 3 列と、手順 5 のプロンプトの列名を自分のキーに置き換えます。置き換えなくても元のデータは `content` 列に全部残るので、あとから取り出せます (HO3 のビューと同じ方法)
- `PARTITION BY` は日付ごとに棚を分ける設定、`CLUSTER BY` は同じ SIM のデータを近くに並べる設定です。期間や SIM で絞ったクエリが安く速くなります

![SQL を実行してテーブルができた画面](images/02_bq_create_table_sql.png)
![[スキーマ] タブ](images/03_bq_table_schema.png)
![[詳細] タブ。パーティションとクラスタリング](images/04_bq_table_details.png)

## 手順 3：認証キーを Secret Manager に入れる
HO1 で作った SAM ユーザーの認証キーを使います (HO2 用に新しく発行しても構いません)。

[セキュリティ] > [Secret Manager] > [シークレットを作成] を 2 回行います。リージョンなどの設定はデフォルトのままです。

| 名前 | シークレットの値 |
|---|---|
| `iot-handson-soracom-auth-key-id` | AuthKeyId (`keyId-...`) |
| `iot-handson-soracom-auth-key` | AuthKey (`secret-...`) |

![シークレットの作成 (値はぼかしています)](images/05_secret_create.png)
![2 つ作ったあとの一覧](images/06_secret_list.png)

## 手順 4：関数用のサービスアカウントを作り、必要な権限だけを付ける
サービスアカウントは、人ではなくプログラムが使う Google Cloud のアカウントです。

1. [IAM と管理] > [サービス アカウント] > [サービス アカウントを作成]
   - 名前: `iot-handson-job`
   - 「このサービス アカウントにプロジェクトへのアクセスを許可」で **BigQuery ジョブユーザー** だけを付ける
2. 続けて、必要な場所にだけ権限を足す (最小権限)
   - BigQuery: データセット `iot_handson` の [共有] > [権限を管理] > [プリンシパルを追加] で、`iot-handson-job@...` に **BigQuery データ編集者**
   - Secret Manager: 2 つのシークレットそれぞれの [権限] タブ > [アクセスを許可] で、`iot-handson-job@...` に **Secret Manager のシークレット アクセサー**

![サービスアカウントの作成](images/07_sa_create.png)
![ロールに BigQuery ジョブユーザーを選ぶ](images/08_sa_role_jobuser.png)
![データセットの権限追加](images/09_bq_dataset_share.png)
![シークレットの権限追加](images/10_secret_permission.png)

## 手順 5：Cloud Run で関数を作る
Cloud Shell もファイルのやり取りも使いません。コンソールのエディタに貼り付けるだけです。

1. [Cloud Run] > **[関数を作成]** (英語表記は "Write a function")
   - サービス名: `iot-handson-harvest-to-bq`
   - リージョン: `asia-northeast1 (東京)`
   - ランタイム: Python の最新 (既定のままで可)
   - 認証: **[認証が必要]** (公開アクセスは許可しない)
2. 同じ画面の詳細設定 ([コンテナ、ボリューム、ネットワーキング、セキュリティ] など) を開く
   - 環境変数: `SORACOM_IMSI` = `<IMSI>`、`BQ_TABLE` = `<PROJECT_ID>.iot_handson.harvest_data`、`INITIAL_LOOKBACK_DAYS` = `30`
   - [シークレットを参照]: `SORACOM_AUTH_KEY_ID` ← `iot-handson-soracom-auth-key-id`、`SORACOM_AUTH_KEY` ← `iot-handson-soracom-auth-key`。バージョンは `latest` ではなく番号 (`1`) で固定するのが公式の推奨です
   - リクエストのタイムアウト: `600` 秒 (既定は 300 秒、最大 3,600 秒 = 60 分。初回は過去分をまとめて取るので余裕を持たせる。HO1 の GAS の上限 6 分より長く取れる。[リクエストのタイムアウト](https://docs.cloud.google.com/run/docs/configuring/request-timeout))
   - [セキュリティ] のサービス アカウント: `iot-handson-job`
3. [作成] を押すと [ソース] タブが開く
   - `main.py` と `requirements.txt` の中身を、AI が生成したコード (または下の本検証のコード) で置き換える
   - 関数のエントリポイント: `run`
   - [保存して再デプロイ]

![関数の作成画面](images/11_run_function_create.png)
![変数とシークレットの設定](images/12_run_function_variables.png)
![ソースタブにコードを貼った画面](images/13_run_function_source.png)
![デプロイ成功。サービス URL が表示される](images/14_run_function_deployed.png)

- ビルドで権限エラーが出たら、Cloud Build のサービスアカウントに必要なロールが足りていません。公式のクイックスタートでは Cloud Run ソース デベロッパー / Cloud Run ビルダーが挙げられています

### AI に頼むときのプロンプト (要点)
全文は [ho2-cloudrun-to-bq/src/prompt.md](src/prompt.md) の「プロンプト本文」です。

- `functions-framework` の HTTP 関数で、エントリポイントは `run`。成功したら追加件数を返し、失敗したら HTTP 500
- 設定は環境変数から読む (認証キーは Secret Manager から環境変数として渡される)
- SORACOM API の呼び方 (認証、ページ送り、429 の再試行) は HO1 と同じ
- 取得の起点は、テーブル内のその IMSI の最新 `ts` の直後
- 一時テーブルに読み込んでから `MERGE` で追加し、`imsi` と `ts` が同じ行は足さない
- 依存ライブラリは `functions-framework`、`requests`、`google-cloud-bigquery` だけ

- 本検証で使ったコード (main.py): [src/main.py](src/main.py)
- requirements.txt: [src/requirements.txt](src/requirements.txt)

## 手順 6：1 時間おきに呼び出す (Cloud Scheduler)
1. 関数を呼ぶ権限を付ける: Cloud Run のサービス `iot-handson-harvest-to-bq` > [セキュリティ] (または [権限]) > [プリンシパルを追加] で、`iot-handson-job@...` に **Cloud Run 起動元**
2. [Cloud Scheduler] > [ジョブを作成]
   - 名前: `iot-handson-harvest-to-bq-hourly`、リージョン: `asia-northeast1`
   - 頻度: `0 * * * *` (毎時 0 分)、タイムゾーン: 日本標準時
   - ターゲット: HTTP、URL: 手順 5 のサービス URL、メソッド: POST
   - Auth ヘッダー: **OIDC トークンを追加**、サービス アカウント: `iot-handson-job`、対象 (オーディエンス): サービス URL をそのまま

![Cloud Run 起動元を付ける](images/15_run_invoker.png)
![Scheduler のジョブ作成](images/16_scheduler_create.png)
![Scheduler の実行設定](images/16_scheduler_create_configuration.png)

## 手順 7：今すぐ実行して確かめる
1. [Cloud Scheduler] の一覧で `iot-handson-harvest-to-bq-hourly` の [⋮] > **[強制実行]**
2. 結果が「成功」になったら、Cloud Run のサービスの [ログ] で「取得 N 件 / 追加 N 件」を確認する
3. BigQuery で次のクエリを実行する

```sql
SELECT DATE(ts, 'Asia/Tokyo') AS day, COUNT(*) AS n, ROUND(AVG(temp), 1) AS temp, ROUND(AVG(co2)) AS co2
FROM `<PROJECT_ID>.iot_handson.harvest_data`
GROUP BY day ORDER BY day;
```

4. もう一度 [強制実行] して、ログが「追加 0 件」になることを確認する (重複しない)

![強制実行して成功](images/17_scheduler_force_run.png)
![「取得 N 件 / 追加 N 件」のログ](images/18_run_function_logs.png)
![日ごとの件数と平均。HO1 と同じデータを SQL で集計できる](images/19_bq_query_result.png)
![2 回目は「追加 0 件」](images/20_run_function_logs_second.png)

本検証の結果: 初回の強制実行で約 3 週間分の 8,181 件が 24 秒で入り、Harvest Data と件数が一致しました。重複はありませんでした。

## 手順 8 (任意)：Connected Sheets で HO1 と同じ見た目にする
新しいスプレッドシート > [データ] > [データコネクタ] > [BigQuery に接続] > `<PROJECT_ID>` > `iot_handson` > `harvest_data`。BigQuery のデータを、スプレッドシートの画面のまま扱えます (HO3 で詳しく使います)。

## 費用と片付け
- 費用の要素: Cloud Run (実行時間)、Cloud Scheduler (ジョブ数)、Secret Manager (シークレット数とアクセス回数)、BigQuery (保存量とクエリ)、Artifact Registry (関数のイメージの保存量)、Cloud Storage (関数のソースコードの保存)。SORACOM 側は Harvest Data の利用料金に加え、データ保持期間延長オプションを有効にしている場合は API での取得にデータエクスポート料金がかかります ([データ保持期間を延長する](https://users.soracom.io/ja-jp/docs/harvest/extend/))。最新の料金は各公式ページで確認してください
- 無料枠に収まらないことがあるもの ([Google Cloud の無料枠](https://docs.cloud.google.com/free/docs/free-cloud-features))
  - Artifact Registry: 無料枠は 0.5 GB です。デプロイを繰り返してイメージがたまると超えることがあります
  - Cloud Storage: 無料枠は米国の一部リージョンだけで、東京は対象外です。ソースコードだけなので、かかってもわずかです
  - Cloud Scheduler (3 ジョブ) と Secret Manager (6 バージョン) の無料枠は、請求先アカウント全体で合算されます
- 片付け: Scheduler のジョブ → Cloud Run のサービス → Artifact Registry のイメージ → ソースコード用のバケット → シークレット 2 つ → サービスアカウント → BigQuery のテーブル (HO3 も続けるならデータセットは残す)
  - イメージ (リポジトリ `cloud-run-source-deploy`) とソースコード用のバケット (`run-sources-<PROJECT_ID>-asia-northeast1`) は、関数のデプロイ時に自動で作られます ([関数のデプロイ](https://docs.cloud.google.com/run/docs/deploy-functions))。ほかの関数やサービスも同じ場所を使うので、このハンズオンの分だけを消してください

## なぜ次が必要か
置き場所の壁はなくなりましたが、取りに行く方式なので次の手間が残ります。
- Cloud Run・Scheduler・コードを自分で管理する
- 取得間隔ぶんデータが遅れる (1 時間おきなら最大 1 時間)
- 重複排除や取りこぼしへの備えを、コードで書く必要がある

HO3 では、SORACOM Funnel でデータが届いた時点で Google Cloud に流し込み、取り込みのコードそのものをなくします。
