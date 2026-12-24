# HO1：SORACOM Harvest のデータを Google スプレッドシートに取り込む

![HO1 の構成図](images/HO1_arch_diagram.png)

## このハンズオンでやること
SORACOM Harvest Data に貯まったデータを、SORACOM API と Google Apps Script (GAS) で定期的にスプレッドシートへ追記します。クラウドの準備は要りません。Google アカウントだけで始められます。

- 時間主導型トリガーで 5 分おきなど、決まった間隔で動かす
- 前回の続きから取り込むので、Harvest Data に貯まっている過去のデータも遡って入る (遡れるのは Harvest Data の保持期間内。標準 40 日、データ保持期間延長オプションで 731 日)
- SORACOM API を呼ぶ権限は、データの読み取りだけに絞る

## 手順 0：データが JSON で保存されているか確かめる
1. SORACOM ユーザーコンソール > [SORACOM Harvest Data] で、自分の SIM のデータを開く
2. データの詳細の [データ] が `{"temp":...}` のような JSON なら OK。`{"payload":"eyJ..."}` なら、デバイスが UDP / TCP で送っていて、Harvest Data が**バイナリデータとして保存 (payload 変換)** しています
3. payload の場合は、SIM グループの [SORACOM Air for セルラー 設定] で**バイナリパーサー**を有効にし、フォーマットに `@json` を指定して保存します。以降のデータが JSON で保存されます
   - 同じグループで Beam / Funnel / Funk を使っているときは、転送先が受け取る形式も変わります。転送先が payload 形式を前提にしているなら、無理に入れなくて構いません (このハンズオンのコードは payload 形式も読めます)
   - 有効にする前のデータは payload のまま残りますが、このハンズオンのコードが自動で戻して取り込みます

![Harvest Data のグラフ](images/01_harvest_data_console_chart.png)
![Harvest Data の一覧](images/01_harvest_data_console_table.png)
![[データ] が payload になっている例](images/02_harvest_payload_detail.png)
![バイナリパーサー @json を有効にした画面](images/03_binary_parser_json.png)

## 手順 1：SAM ユーザーを作り、権限を絞る
SAM ユーザーは、SORACOM のアカウントの中に作る「用途ごとの利用者」です。GAS に渡すキーには、データの読み取りだけを許します。

1. [セキュリティ] > [SAM ユーザー] > [SAM ユーザーを作成] (例: `iot-handson`)
2. [権限設定] で次の権限だけを付ける

```json
{"statements":[{"effect":"allow","api":["DataEntry:getDataEntries"]}]}
```

![SAM ユーザーの作成](images/04_sam_user_create.png)
![権限は Harvest Data の読み取りだけ](images/05_sam_user_permission.png)

## 手順 2：認証キーを発行する
[認証キー] > [認証キーを生成] で、AuthKeyId (`keyId-...`) と AuthKey (`secret-...`) を控えます。**AuthKey はこの画面でしか見られません。**

![認証キーの生成 (値はぼかしています)](images/06_sam_authkey_create.png)

## 手順 3：スプレッドシートと Apps Script を用意する
1. Google ドライブで [新規] > [Google スプレッドシート]。名前は `iot-handson-harvest-to-sheets`
2. [拡張機能] > [Apps Script] を開く。プロジェクト名も `iot-handson-harvest-to-sheets`

![Apps Script を開いた画面](images/08_apps_script_open.png)

## 手順 4：生成 AI でコードを作り、貼り付ける
1. 生成 AI (Gemini / ChatGPT / Claude など) に、下の「AI に頼むときのプロンプト」を渡す
2. 出てきたコードを Apps Script のエディタ (`コード.gs`) に貼り付けて保存する

![AI にプロンプトを渡してコードが返ってきた画面](images/09_ai_prompt.png)
![Apps Script にコードを貼った画面](images/10_apps_script_code.png)

### AI に頼むときのプロンプト (要点)
プロンプトの全文は [ho1-harvest-to-sheets/src/prompt.md](src/prompt.md) の「プロンプト本文」です。押さえているポイントは次のとおりです。

- 時間主導型トリガーで動くメイン関数と、トリガーを作る関数 `setupTrigger` を作る
- 日本カバレッジの `https://api.soracom.io` を使う。`POST /v1/auth` で認証し、`GET /v1/data/Subscriber/{IMSI}` で取得する
- 取得の起点は「シートに書き込み済みの最新 timestamp の直後」。シートが空なら過去 N 日分 (既定 30 日)
- 1,000 件を超えたら `x-soracom-next-key` でページを送る。HTTP 429 (呼びすぎ) のときだけ待って再試行する
- 受信したキーに合わせて列を自動で増やす。`{"payload":"<Base64>"}` なら戻してから列にする
- GAS の 1 回 6 分の上限に備え、同時実行の防止・5 分での打ち切り・まとめ書きをする

- 本検証で使ったコード (Code.gs): [src/Code.gs](src/Code.gs)

## 手順 5：スクリプト プロパティを登録する
認証キーはコードに直接書かず、スクリプト プロパティ (Apps Script の設定値の置き場) に入れます。

[プロジェクトの設定] (歯車) > [スクリプト プロパティ] > [スクリプト プロパティを追加]

| プロパティ | 値 |
|---|---|
| `SORACOM_AUTH_KEY_ID` | 手順 2 の AuthKeyId |
| `SORACOM_AUTH_KEY` | 手順 2 の AuthKey |
| `SORACOM_IMSI` | 対象の IMSI (複数ならカンマ区切り) |
| `INITIAL_LOOKBACK_DAYS` (任意) | 初回に遡る日数。既定 30 |

![スクリプト プロパティ (値はぼかしています)](images/11_script_properties.png)

## 手順 6：手動で実行して取り込み、定期実行にする
1. エディタで関数 `fetchHarvestData` を選んで [実行]
2. 初回は権限の承認画面が出るので許可する (「このアプリは Google で確認されていません」と出たら [詳細] > [(プロジェクト名) に移動])
3. 実行ログに「IMSI ...xxxx: N 件を追記しました」と出たら、シート `harvest` を確認する

![権限の承認ダイアログ](images/12_authorization_dialog.png)
![権限の確認画面](images/12_authorization_check.png)
![実行ログ](images/13_execution_log.png)
![取り込まれたシート。列はデータのキーから自動で増える](images/14_sheet_result.png)

4. 続けて、関数 `setupTrigger` を実行すると 5 分おきのトリガーができます。画面の [トリガー] (時計のアイコン) > [トリガーを追加] で、関数 `fetchHarvestData`・時間主導型・間隔を選んで作ってもかまいません。以降は前回の続きから自動で追記されます

![トリガーの一覧](images/15_trigger.png)
![[実行数] の画面。1 回の所要時間が見える](images/16_executions.png)

## HO1 でわかったこと：どこで壁に当たるか
スプレッドシートと GAS には上限があります (2026 年 12 月時点の Google 公式情報: [Apps Script の割り当て](https://developers.google.com/apps-script/guides/services/quotas)、[Google ドライブに保存できるファイル](https://support.google.com/drive/answer/37603))。

| 項目 | 個人アカウント | Google Workspace |
|---|---|---|
| スプレッドシート 1 ファイルのセル数 | 2,000 万セル | 2,000 万セル |
| Apps Script 1 回の実行時間 | 6 分 | 6 分 |
| トリガーの合計実行時間 | 90 分 / 日 | 6 時間 / 日 |

- 台数が増えると、1 回の実行時間が台数に比例して延び、いずれ 6 分の上限に当たります。本検証のコードでは約 240 台が目安です
- 送信間隔が短いと、セル数が先に壁になります。1 分おきにデータを送るデバイスが 10 台あり、1 件をシートの 7 列に記録する場合、約 6.5 か月で 2,000 万セルに届きます
- 実行間隔を広げれば 1 日の合計実行時間は減りますが、データの鮮度が落ちます (最大で間隔ぶん遅れる)
- 行が増えるほど、フィルタやグラフの操作が重くなります。複数人での分析や、ほかのデータとの突き合わせもしづらくなります

## 費用と片付け
- 費用: スプレッドシートと Apps Script は、上限の範囲内なら追加料金はかかりません。SORACOM 側は Harvest Data の利用料金がかかります (毎月 31 日分の基本料金は無料。SIM 1 枚なら収まり、2 枚以上で使い続けると超えます。[SORACOM Harvest の料金](https://soracom.jp/services/harvest/))。Harvest Data のデータ保持期間延長オプションを有効にしている場合は、API での取得にもデータエクスポート料金 (Harvest Data からの読み出しにかかる料金) がかかります ([データ保持期間を延長する](https://users.soracom.io/ja-jp/docs/harvest/extend/))。最新の料金は公式ページで確認してください
- 片付け
  - Apps Script の [トリガー] で `fetchHarvestData` のトリガーを削除する
  - SORACOM で SAM ユーザーの認証キーを削除する (使わなければ SAM ユーザーごと)
- 注意: シートを共有すると、編集者はスクリプト プロパティ (認証キー) を見られます。共有するなら、権限を絞った SAM ユーザーのキーだけを置きます

## なぜ次が必要か
貯め続ける時系列データを、行数や実行時間を気にせず置いて分析できる場所が欲しくなります。そこで HO2 では、同じ取得処理をクラウドで動かし、データ分析基盤の BigQuery に入れます。
