# HO3：SORACOM Funnel から Pub/Sub 経由で BigQuery に取り込む

![HO3 の構成図](images/HO3_arch_diagram.png)

## このハンズオンでやること
デバイスが送ったデータを、SORACOM Funnel が Pub/Sub に転送します。Pub/Sub は、メッセージを受け取って複数の届け先に配る Google Cloud のサービスです。そこから BigQuery (分析用) と Cloud Storage (生データの保管) に自動で書き込みます。最後に Connected Sheets と Data Studio で見えるようにします。

- 取り込みのコードとサーバーが要らない
- 取得間隔を考えなくてよい (届いてから約 1〜2 秒で Pub/Sub に入る)
- デバイスには Google Cloud の認証情報を持たせない (SORACOM の認証情報ストアで管理する)

使う名前は次のとおりです。

| もの | 名前 |
|---|---|
| Pub/Sub トピック | `iot-handson-funnel` |
| Funnel 用サービスアカウント | `iot-handson-funnel-publisher` |
| 認証情報ストアの ID | `iot-handson-funnel-pubsub` |
| Cloud Storage バケット | `<PROJECT_ID>-iot-handson-funnel-raw` (全世界で一意) |
| Cloud Storage サブスクリプション | `iot-handson-funnel-to-gcs` |
| BigQuery テーブル / ビュー | `iot_handson.funnel_messages` / `iot_handson.funnel_view` |
| BigQuery サブスクリプション | `iot-handson-funnel-to-bq` |

## 手順 0：前提
- **HO3 から始める場合**は、トップの README の「[HO1 以外から始める場合の準備](../README.md#ho1-以外から始める場合の準備)」を済ませてから手順 1 に進みます (SIM グループ、Unified Endpoint への送信、Google Cloud のプロジェクトと API、データセット `iot_handson`)
- HO1・HO2 を済ませた場合は、同じ SIM グループに Funnel を**追加**します。Harvest Data への保存と HO2 の取り込みはそのまま続きます
- Funnel は**設定したあとに届いたデータだけ**を転送します。Harvest Data の過去データは移りません
- **サービスアカウントキーを作れるか、先に確認してください。** 2024 年 5 月 3 日以降に作成された Google Cloud の組織では、組織のポリシー `iam.disableServiceAccountKeyCreation` により、キーの作成が既定で禁止されています。該当する場合は、組織のポリシーの管理者に、ハンズオン用のプロジェクトを例外にできるか相談してください ([サービス アカウント キーの作成と削除](https://docs.cloud.google.com/iam/docs/keys-create-delete))
- Funnel から Pub/Sub に送るところだけを最小構成で試すなら、SORACOM のドキュメント「[Google Cloud Pub/Sub アダプターを使用する](https://users.soracom.io/ja-jp/docs/funnel/google-cloud-pubsub/)」も参考になります。このハンズオンでは、Funnel 用のサービスアカウントの権限をプロジェクト全体ではなくトピックにだけ付けるなど、運用を意識した設定にしています (手順 2)

## 手順 1：Pub/Sub のトピックを作る
[Pub/Sub] > [トピック] > [トピックを作成]
- トピック ID: `iot-handson-funnel`
- [デフォルトのサブスクリプションを追加する] に**チェックを入れる** (`iot-handson-funnel-sub`。手順 3 の受信確認に使い、確認後に削除します)
- その他のチェック (スキーマ、取り込み、メッセージ保持、BigQuery にエクスポート、Cloud Storage にバックアップ) は**入れない**。手順 4〜6 で自分で設定します

![トピックの作成](images/01_pubsub_topic_create.png)

## 手順 2：Funnel 用のサービスアカウントとキーを作る
1. [IAM と管理] > [サービス アカウント] > [サービス アカウントを作成]
   - 名前: `iot-handson-funnel-publisher`
   - 「プロジェクトへのアクセスを許可」は**何も付けずに** [完了]。権限はトピックにだけ付けます (キーが漏れたときの影響をトピック 1 つに絞る)
2. [Pub/Sub] > トピック `iot-handson-funnel` > 右の [権限] パネル > [プリンシパルを追加] で、`iot-handson-funnel-publisher@...` に **Pub/Sub パブリッシャー**
3. サービスアカウント `iot-handson-funnel-publisher` > [鍵] > [キーを追加] > [新しい鍵を作成] > JSON > [作成]。JSON ファイルがダウンロードされます
   - **このファイルは手順 3 で貼り付けたらすぐ削除してください。** リポジトリやチャットに置かないでください

![サービスアカウントの作成](images/02_sa_create.png)
![トピックの [権限] パネル](images/03_topic_publisher_info-panel.png)
![トピックにだけパブリッシャーを付ける](images/03_topic_publisher_role.png)
![鍵の作成 (中身は写していません)](images/04_sa_key_create.png)

## 手順 3：SORACOM の認証情報ストアと Funnel を設定する
1. SIM グループ > [SORACOM Funnel 設定] を ON にする
   - 転送先サービス: **Google Cloud Pub/Sub**
   - 転送先トピック: `iot-handson-funnel`
   - 認証情報: [+] で登録。認証情報 ID `iot-handson-funnel-pubsub`、種別「Google Service Account (JSON)」、Credentials に手順 2 の JSON の中身を貼る
   - 送信データ形式: **JSON**。JSON でないデータは Funnel が `400 Invalid JSON` で受け付けません。生のバイナリを送るデバイスは、バイナリパーサーで先に JSON にしておきます
   - [SIM ID を追加]: **ON**
   - [ペイロードのみ転送する]: OFF (データ本体が `data`、imsi・timestamp などが `attributes` に入る)
2. [保存]
3. ダウンロードした JSON ファイルを削除する
4. 受信確認: [Pub/Sub] > [サブスクリプション] > `iot-handson-funnel-sub` > [メッセージ] > [PULL]。デバイスの次の送信で 1 件出れば OK
   - 次の送信を待たずに試すなら、デバイスで次のコマンドを実行します。Funnel だけを有効にしたグループでは `204 No Content`、Harvest Data も有効なグループでは `200 OK` と、サービスごとの結果が返ります
     ```bash
     curl -v -H content-type:application/json -d '{"temp":25.5,"humi":52.5,"co2":797}' uni.soracom.io
     ```

![認証情報を登録する前。[+] の位置](images/05_funnel_setting_before.png)
![Funnel の設定](images/05_funnel_setting_final.png)
![認証情報ストアの一覧](images/06_credentials_store.png)
![PULL で data と attributes が見える](images/07_pubsub_pull.png)

- 届かないときは、SORACOM コンソールで SIM の [ログ] を見ます (認証エラーなどが出ます)
- 受信確認が終わったら `iot-handson-funnel-sub` は削除します。残すと未確認のメッセージが 7 日間たまり、料金のもとになります

## 手順 4：生データを Cloud Storage に保管する
あとで別の用途に使えるよう、届いたままのデータを Cloud Storage に残します。

1. [Cloud Storage] > [バケット] > [作成]
   - 名前: `<PROJECT_ID>-iot-handson-funnel-raw`
   - ロケーションタイプ: Region、`asia-northeast1 (東京)`
   - その他はデフォルト。「削除 (復元可能な削除) ポリシー」7 日は、保存期間ではなく**削除したファイルを戻せる期間**です。保持ポリシーは付けません (付けると片付けで削除できなくなる)
   - 「公開アクセスの防止」ダイアログは、チェックのまま [確認]
2. [Pub/Sub] > トピック `iot-handson-funnel` > [サブスクリプション] タブ > [サブスクリプションを作成]
   - サブスクリプション ID: `iot-handson-funnel-to-gcs`
   - 配信タイプ: **Cloud Storage への書き込み**、バケット: 1 で作ったもの
   - 「サービス エージェントに権限がありません」と出たら [権限を設定] を押し、[閲覧者のロールの付与] と [作成者のロールを付与] を**両方**押す (このバケットにだけ権限が付く)
   - ファイル形式: **Avro**、[メタデータを書き込む] に**チェック** (受信時刻や attributes も残る。Text だと本体しか残らない)
   - バッチの最大時間: 5 分 (デフォルト)
   - 有効期限: **期限切れにしない** (デフォルトの 31 日は「31 日間動きがないとサブスクリプションが自動削除」の意味)
3. 5〜10 分後にバケットを開き、ファイルができていることを確認する

![バケットの作成](images/08_gcs_bucket_create.png)
![配信タイプとバケット](images/09_gcs_subscription_1.png)
![権限の警告と Avro・メタデータ](images/09_gcs_subscription_2.png)
![[権限を設定] のパネル](images/09_gcs_subscription_2.5.png)
![権限 OK の表示とバッチの最大時間](images/09_gcs_subscription_2.7.png)
![バケットにファイルが並んだ画面](images/10_gcs_objects.png)

- 送信頻度が低い IoT データでは、1 ファイルに 1〜2 件の小さなファイルがたくさんできます (本検証では約 1 KB のファイルが 1 分に 1 つ)。費用への影響は小さいです

## 手順 5：BigQuery にテーブルを作る
1. [BigQuery] > [BigQuery Studio] > 新しいクエリタブ。HO2 と違い、**ロケーションの設定は不要**です (既存のデータセット `iot_handson` を参照するので、自動で東京で実行されます)
2. 下の SQL を貼って [実行]
3. データセット `iot_handson` > [共有] > [権限を管理] > [プリンシパルを追加] で、Pub/Sub のサービスエージェント `service-<プロジェクト番号>@gcp-sa-pubsub.iam.gserviceaccount.com` に **BigQuery データ編集者** を付ける
   - サービスエージェントの探し方: [IAM] で [Google 提供のロール付与を含める] にチェック → 「Cloud Pub/Sub Service Account」の行

- テーブルを作る SQL (create_table.sql): [src/create_table.sql](src/create_table.sql)

- 列は Pub/Sub が書き込む 5 列だけです。デバイスのデータは `data` 列に JSON のまま入るので、キー名が違うデバイスでもこのまま使えます

![SQL を実行してテーブルができた画面](images/11_bq_create_table_query-result.png)
![[スキーマ] タブ](images/12_bq_table_schema.png)
![[IAM] でサービスエージェントを探す](images/13_bq_dataset_share_pubsub_IAM-Service-Agent.png)
![データセットの [共有] > [権限を管理]](images/13_bq_dataset_share_pubsub_manage-auth-guide.png)
![サービスエージェントにデータ編集者を付ける](images/13_bq_dataset_share_pubsub.png)

## 手順 6：BigQuery サブスクリプションを作る
[Pub/Sub] > トピック `iot-handson-funnel` > [サブスクリプションを作成]
- サブスクリプション ID: `iot-handson-funnel-to-bq`
- 配信タイプ: **BigQuery への書き込み**、データセット `iot_handson`、テーブル `funnel_messages`
- スキーマの構成: **スキーマを使用しない**
- [メタデータを書き込む]: **チェック** (外すと `data` しか入らず、imsi・timestamp・publish_time が失われる)
- 有効期限: **期限切れにしない** (手順 4 と同じ)
- その他はデフォルト → [作成]

デバイスの次の送信のあと、BigQuery でデータが入ったことを確認します。書き込み直後は [プレビュー] に出ないことがあります (ストリーミング バッファにある間)。そのときはクエリで見ます。

```sql
SELECT * FROM iot_handson.funnel_messages ORDER BY publish_time DESC LIMIT 10
```

![トピックの [サブスクリプションを作成]](images/14_bq_subscription_create-new-guide.png)
![配信タイプ・テーブル・権限 OK の表示](images/14_bq_subscription.png)
![data と attributes に JSON が入った](images/15_bq_table_preview.png)

## 手順 7：ビューを作る (Gemini in BigQuery に SQL を書かせる)
ビューは「保存しておく SELECT 文」です。JSON のままの `data` 列を、温度・湿度・CO2 の列に分けた「見るための表」を作ります。SQL は Gemini in BigQuery に書かせます。

前提: プロジェクトで Gemini for Google Cloud API が有効で、自分に「Gemini for Google Cloud ユーザー」または「BigQuery Studio ユーザー」のロールがあること。プロンプトは英語だけに対応しています。

1. BigQuery Studio の新しいクエリタブで、エディタ左端のペンと星のアイコンを押すと「Gemini による SQL 生成」が開く (出ないときは、ツールバーの Gemini ボタンで「SQL 生成ツール」にチェックが入っているか確認)
2. 下のプロンプトを貼って [生成]。参照テーブルが `funnel_messages` でなければ [テーブルソースを追加] で選ぶ
3. 生成された SQL はエディタに差分表示 (緑) で入る。中身を確認して [承認して実行]
   - **`AS TEMP` と大文字で出ることがあります。** 承認前にエディタ上で `temp` に書き換えてください (本検証では 2 回とも大文字でした)
   - 生成のたびに SQL の形は変わりますが、結果が同じなら問題ありません
4. `SELECT * FROM iot_handson.funnel_view ORDER BY ts DESC LIMIT 20` を実行して、列に分かれたことを確認する

**自分のデバイスのキーが違うとき**: 先に下の「キーを確かめる SQL」で `data` のキーを確かめ、プロンプトの `Example data` の行・`temp, humi, co2` の行・列名の一覧を自分のキーに置き換えます。

### AI に頼むときのプロンプト (Gemini in BigQuery 用)

```text
Write a BigQuery SQL statement: CREATE OR REPLACE VIEW `iot_handson.funnel_view` AS a SELECT from `iot_handson.funnel_messages`.
The table is written by a Pub/Sub BigQuery subscription. Columns: subscription_name STRING, message_id STRING, publish_time TIMESTAMP, data JSON, attributes JSON.
Example data: {"temp":25.5,"humi":52.5,"co2":797,"binaryParserEnabled":true}
Example attributes: {"imsi":"999990000000000","simId":"8900000000000000000","timestamp":"1796614489106","sourceProtocol":"udp"}
View columns:
- ts: attributes.timestamp (Unix epoch milliseconds as a string) converted to TIMESTAMP
- ts_jst: ts as DATETIME in Asia/Tokyo
- imsi, sim_id: attributes.imsi and attributes.simId as STRING
- temp, humi, co2: from data, as FLOAT64 using SAFE_CAST so bad values become NULL
- Do not include data.binaryParserEnabled
- publish_time, message_id as they are
Use these column aliases exactly as written, in lowercase: ts, ts_jst, imsi, sim_id, temp, humi, co2, publish_time, message_id.
If several rows have the same message_id, keep only one (QUALIFY ROW_NUMBER()).
Add short comments in Japanese.
```

- 本検証で使ったビューの SQL (create_view.sql): [src/create_view.sql](src/create_view.sql)
- キーを確かめる SQL (sample_row.sql): [src/sample_row.sql](src/sample_row.sql)

- `ts_jst` を用意するのは、Connected Sheets が時刻を UTC で表示するためです
- `QUALIFY` の行は重複よけです。BigQuery サブスクリプションは「少なくとも 1 回」届ける仕組みで、まれに同じメッセージが 2 回入ります。HO2 では MERGE のコードが必要でしたが、ここでは 1 行で済みます

![sample_row.sql の結果](images/16_ai_view_prompt_prep.png)
![「Gemini による SQL 生成」にプロンプトを入れた画面](images/16_ai_view_prompt_SQL-generator.png)
![生成された SQL が差分表示される](images/16_ai_view_prompt-generated-sql.png)
![TEMP を temp に書き換える](images/16_ai_view_fix.png)
![ビューができた画面](images/16_ai_view_prompt-sql-result.png)
![ビューの列。temp / humi / co2 が数値の列になった](images/17_bq_view_result.png)

## 手順 8：Connected Sheets でつなぐ
Connected Sheets は、BigQuery のデータをスプレッドシートの画面のまま扱える機能です。データはスプレッドシートにコピーされないので、セル数の上限を気にしなくて済みます。

1. 新しいスプレッドシート (例: `iot-handson-funnel-connected-sheets`) > [データ] > [データコネクタ] > [BigQuery に接続] > `<PROJECT_ID>` > `iot_handson` > **`funnel_view`** > [接続]
2. [ピボットテーブル] で新しいシートに作成する
   - 行: `ts_jst` を **2 回** 足し、上をグループ化「年-月-日」、下を「時」にする (「時」だけだと、別の日の同じ時刻が 1 行にまとまってしまう)
   - 値: `temp` `humi` `co2`、集計は **AVERAGE** (既定の SUM のままだと、1 時間ぶんの合計になってしまう)
   - フィルタ: `ts_jst` を「過去 1 週間以内の日付」
3. (任意) 共有する。シートを共有するだけなら、相手は取り込まれた結果を見られますが、データの更新はできません。相手にも更新させるなら、**BigQuery ジョブユーザー** (プロジェクト) と **BigQuery データ閲覧者** (データセット) を付けてからシートを共有します (トップの README の「可視化と共有について」)

![[データ] > [データコネクタ] > [BigQuery に接続]](images/18_connected_sheets_guide.png)
![funnel_view を選んで接続](images/18_connected_sheets_connect-funnel-view.png)
![データソースシートのプレビュー](images/18_connected_sheets_preview.png)
![ピボットの結果。日付の下に 1 時間ごとの平均が並ぶ](images/19_connected_sheets_pivot.png)

- データは自動では更新されません。[更新] を押すか、[更新オプション] で定期更新を設定します。更新のたびに BigQuery のクエリ料金がかかります (本検証のプレビューで約 53 KB)

## 手順 9：Data Studio でダッシュボードを作る
Data Studio は、2026 年 4 月に Looker Studio から名称が変わったサービスです。

1. Data Studio (https://datastudio.google.com/) > [作成] > [レポート]。レポート名を `iot-handson-funnel-dashboard` にする
2. 初回は「データポータル API を承認する」ダイアログ → [続行]。データの追加で BigQuery > `<PROJECT_ID>` > `iot_handson` > `funnel_view` > [追加]
3. データソース `funnel_view` の設定を変える ([リソース] > [追加済みのデータソースの管理] > [編集])
   - `ts_jst` のタイプ: **日付と時刻 > 日付 時 分**
   - `temp` `humi` `co2` の集計: **平均値** (どのグラフでも既定が平均になる)
   - [データの更新頻度]: 既定の 12 時間から短くする (本検証では 4 時間)
4. ダッシュボードを組む (例)
   - 1 段目: 見出し「オフィス環境モニタ」と期間設定 (既定: 今日)
   - 2 段目: スコアカード 3 つ (温度・湿度・CO2 の期間平均。比較期間を「前日」にすると前日比が出る)
   - 3 段目左: 温度・湿度の時系列グラフ (湿度は右軸。縦軸の範囲を決めないと線が平らに潰れる)
   - 3 段目右: CO2 の時系列グラフに、参照線 1,000 ppm (換気の目安) を引く
5. [表示] で閲覧モードにして確認する

![[作成] > [レポート]](images/20_datastudio_top.png)
![データポータル API の承認](images/20_datastudio_enable-API.png)
![funnel_view を追加する](images/20_datastudio_add_bq-view.png)
![データソースの設定](images/21_datastudio_field-settings.png)
![完成したダッシュボード](images/21_datastudio_dashboard.png)

- つまずきやすい点
  - グラフに点が 1 つしか出ないときは、グラフ側の `ts_jst` が「日付」単位になっています。グラフの [設定] でタイプを **日付、時、分** にします
  - ディメンションが `ts` (UTC) になっていると、線が 9 時間ずれます。`ts_jst` を使います
- データの認証情報は「オーナーの認証情報」(既定) のままにすると、閲覧者に BigQuery の権限を付けずにダッシュボードだけを共有できます。「閲覧者の認証情報」にした場合は、閲覧者に BigQuery の権限が要ります (トップの README の「可視化と共有について」)

## 本検証の結果
| 確認したこと | 結果 |
|---|---|
| HO2 のテーブルとの突き合わせ (12-07 の約 5 時間) | 283 件すべてで、時刻 (1 秒以内) と温度・湿度・CO2 が一致 |
| 重複 | ビューで重複なし |
| 遅延 | Funnel の処理から Pub/Sub の受信まで 0.8〜2 秒 |
| 権限 | Funnel 用のサービスアカウントはトピックへの送信だけ。Pub/Sub のサービスエージェントはデータセットとバケットへの書き込みだけ |

## 費用と片付け
- 費用の要素: SORACOM Funnel (リクエスト数)、Pub/Sub (データ量)、Cloud Storage (保存量と書き込み回数)、BigQuery (保存量とクエリ。Connected Sheets と Data Studio の更新もクエリ)。最新の料金は各公式ページで確認してください
- 無料枠の対象外のものと、超えやすいもの。金額は、デバイス 1 台が 1 分おきに 1 KB のデータを送る場合の概算です (2026 年 12 月時点)

  | 対象 | 無料枠 | 1 か月の目安 |
  |---|---|---|
  | Pub/Sub の BigQuery / Cloud Storage サブスクリプション | 対象外。Pub/Sub の無料枠 (毎月 10 GiB) は使えない ([Pub/Sub の料金](https://cloud.google.com/pubsub/pricing)) | それぞれ約 0.002 ドル |
  | Cloud Storage (東京) | 対象外。無料枠は米国の一部リージョンだけ ([Cloud Storage の料金](https://cloud.google.com/storage/pricing)) | 書き込みが約 0.16 ドル (本検証では 1 日約 1,080 ファイル。バッチの最大時間は 5 分でも、それより早く分かれて書き出される)。保存量の料金は別 |
  | SORACOM Funnel | 毎月 50,000 リクエスト ([SORACOM Funnel の料金](https://soracom.jp/services/funnel/)) | 1 台なら無料枠内 (約 43,200〜44,640 リクエスト)。2 台以上で超える |
- 片付けの順番: SIM グループの Funnel 設定を OFF → サブスクリプション (`iot-handson-funnel-to-bq`、`iot-handson-funnel-to-gcs`、残っていれば `iot-handson-funnel-sub`) → トピック → バケット → テーブルとビュー → サービスアカウント (キーごと) → 認証情報ストアの `iot-handson-funnel-pubsub`

## なぜ次が必要か
データは自動で貯まり、見えるようになりました。でも「いつもと違う」には、人がグラフを見て気づくしかありません。次の HO4 では、BigQuery の中で SQL だけを使い、予測と異常検知に進みます。
