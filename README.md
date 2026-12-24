# SORACOM と Google Cloud で小さく始める IoT データ分析基盤ハンズオン ： IoT データを集めて、貯めて、見て、AI で予測する

SORACOM に届いた IoT デバイスのデータを Google Cloud の BigQuery に取り込み、見える化し、SQL だけで予測と異常検知まで進む 4 本のハンズオンです。

## はじめに

### このガイドで作るもの
IoT デバイスが SORACOM に送ったセンサーデータ (温度・湿度・CO2) を、Google のサービスに取り込んで見えるようにします。HO1〜HO3 では取り込み方を 3 段階で変えながら、それぞれの良いところと限界を体験します。HO4 では、貯めたデータを BigQuery の AI 関数で予測・異常検知にかけます。

| # | ハンズオン | 使うもの | ひとことで | こんなときに |
|---|---|---|---|---|
| [HO1](ho1-harvest-to-sheets/) | Harvest → スプレッドシート | SORACOM Harvest Data、SORACOM API、Google Apps Script、Google スプレッドシート | いつものスプレッドシートで、今日から始める | Harvest Data にデータを貯めて IoT を始めた。手軽にスプレッドシートで見たい |
| [HO2](ho2-cloudrun-to-bq/) | Harvest → Cloud Run → BigQuery | Cloud Run functions、Cloud Scheduler、Secret Manager、BigQuery | 置き場所を、行数を気にしなくてよい BigQuery に移す | 毎日見るデータの量が、スプレッドシートの限界に近づいてきた |
| [HO3](ho3-funnel-pubsub-bq/) | Funnel → Pub/Sub → BigQuery / Cloud Storage | SORACOM Funnel、Pub/Sub、BigQuery、Cloud Storage、Gemini in BigQuery、Connected Sheets、Data Studio | 取り込みのコードをなくし、届いた瞬間に流れ込ませる | デバイスが増えていき、クラウド側の取り込みを広げやすくしたい |
| [HO4](ho4-bqml-forecast/) | BigQuery の AI 関数で予測・異常検知 | BigQuery (AI.FORECAST / AI.DETECT_ANOMALIES、TimesFM)、Data Studio | SQL だけで「この先どうなるか」「いつもと違う」がわかる | データは貯まっているが活かせていない。予防保全や需要予測に取り組みたい |

4 つは順番に積み上がるように作っています。HO1 → HO2 で「置き場所」の壁 (セル数・実行時間・シートの重さ) が、HO2 → HO3 で「取り込みの運用」の壁 (コード・スケジュール・重複・鮮度) がなくなり、HO3 → HO4 で「データを見る」から「予測・検知に使う」へ進みます。HO4 は同梱のサンプルデータでも試せるので、HO4 だけ試すこともできます。

### 進め方の例
必ずしも HO1 から順番にたどる必要はありません。今の状況に近いところから始めてください。

| 進め方 | 向いている状況 |
|---|---|
| HO1 → HO2 → HO4 | デバイスと SORACOM 側の設定は変えずに、クラウド側だけを作り替えて広げたい |
| HO1 → HO3 → HO4 | Harvest Data への保存は続けながら、Funnel を追加して取り込みを自動にしたい |
| HO3 → HO4 | 最初から Google Cloud にデータを貯めて、あとの拡張に備えたい |
| HO4 のみ | デバイスがなくても、同梱のサンプルデータで予測・異常検知を試したい |

HO4 の入力には、HO2 の `harvest_data` と HO3 の `funnel_view` のどちらも使えます (HO4 手順 0)。

これから IoT システムを計画・設計する場合は、HO1 から一通り目を通してください。各 HO の冒頭と「なぜ次が必要か」に、その構成の良いところと限界をまとめています。末尾の「付録：HO1〜HO3 の比較」も、構成を選ぶときの材料になります。

### 想定する読者
- AWS や Google Cloud は触ったことがあり、AI にコードを書かせることにも抵抗がない
- データベースは概念がわかる程度。設計は求めません。このガイドのとおりに作れば動きます

### このガイドの読み方
- コードと SQL は、**AI に頼むときのプロンプト**とセットで載せています。プロンプトを AI に渡して作らせても、検証で使ったコードをそのまま貼っても構いません
- データベースの用語は、初めて出てきたところで言い換えます
- 画像は 2026 年 12 月時点の画面です。画面の表記が変わっていることがあります
- `<PROJECT_ID>` は自分の Google Cloud のプロジェクト ID、`<IMSI>` は自分の SIM の IMSI に置き換えてください

### 準備するもの
- SORACOM のアカウントと、データを送っているデバイス (IoT SIM) 1 台
  - 本ガイドの検証では、温度・湿度・CO2 を JSON で 1 分おきに送るデバイスを使いました (`{"temp":25.5,"humi":52.5,"co2":797}`)
- Google アカウント (HO1)。Google Cloud のプロジェクト (HO2〜HO4)。リージョンは東京 (asia-northeast1) を使います
- 作るものの名前は `iot-handson-` (BigQuery は `iot_handson`) で始めます。片付けのときに探しやすくなります

### HO1 以外から始める場合の準備
HO2〜HO4 は、前の HO で作ったものを使う前提で書いています。HO2〜HO4 のどれかから始める場合は、先に次を済ませてください。前の HO を済ませた人は、ここを飛ばして構いません。

**SORACOM 側 (HO2・HO3)**
- IoT SIM を SIM グループに入れる ([グループを作成する](https://users.soracom.io/ja-jp/docs/group-configuration/create-group/)、[IoT SIM が所属するグループを切り替える](https://users.soracom.io/ja-jp/docs/group-configuration/set-group/))。HO1・HO2 は Harvest Data を、HO3 は Funnel をこのグループで有効にします
- デバイスの送信先を Unified Endpoint (`uni.soracom.io`) にする ([Unified Endpoint](https://users.soracom.io/ja-jp/docs/unified-endpoint/))。データの形は、次の「送信データの形について」を参照してください
- HO2 から始める場合は、HO1 の手順 0 (データが JSON で保存されているか) と手順 1 (SAM ユーザーと認証キー) も済ませます。HO2 はこの認証キーで Harvest Data を読みます

**Google Cloud 側 (HO2〜HO4)**
- 課金を有効にしたプロジェクト ([プロジェクトの作成と管理](https://docs.cloud.google.com/resource-manager/docs/creating-managing-projects)、[プロジェクトの課金を有効にする](https://docs.cloud.google.com/billing/docs/how-to/modify-project))。検証用に新しく作ると、片付けがプロジェクトごと消すだけで済みます
- 作業する人の権限は、プロジェクトのオーナーを想定しています。HO2・HO3 ではサービスアカウントやトピック・データセットに権限を付けるため、編集者だけでは足りないことがあります ([ロールの概要](https://docs.cloud.google.com/iam/docs/roles-overview))
- 使う API を有効にする ([API の有効化](https://docs.cloud.google.com/service-usage/docs/enable-disable))。すでに有効なら不要です
  - 共通: BigQuery API
  - HO3: Cloud Pub/Sub API、Cloud Storage API
  - HO2 で追加する API は HO2 の手順 1 にあります
- HO3 ではサービスアカウントキーを作ります。2024 年 5 月 3 日以降に作成された Google Cloud の組織では、キーの作成が既定で禁止されているので、先に管理者へ確認してください (HO3 手順 0)
- BigQuery にデータセット `iot_handson` を東京に作る (HO3・HO4。HO2 は手順 2 で作ります)。BigQuery Studio で [クエリ設定] > [詳細オプション] > [データのロケーション] を `asia-northeast1` にしてから、次の SQL を実行します ([データセットの作成](https://docs.cloud.google.com/bigquery/docs/datasets))
  ```sql
  CREATE SCHEMA IF NOT EXISTS `iot_handson`
  OPTIONS (location = 'asia-northeast1');
  ```

### 送信データの形について (HO1〜HO3 共通)
いちばん効く準備は、**SORACOM に届いた時点でデータを JSON にしておくこと**です。

| デバイスの送り方 | やること |
|---|---|
| JSON を HTTP で送る | ヘッダーに `Content-Type: application/json` を付けて送る。HO3 では Funnel の送信データ形式を「JSON」にする (「(指定しない)」のまま Unified Endpoint に HTTP で送ると、ヘッダーにかかわらずテキストとして扱われる) |
| UDP / TCP で JSON の文字列を送る | SIM グループでバイナリパーサー `@json` を有効にする (HO1 手順 0)。UDP / TCP のデータは、中身が JSON でもそのままではバイナリとして扱われる |
| 生のバイナリ (バイト列) を送る | バイナリパーサーのカスタムフォーマット (例 `temp:0:int16:/10`) で JSON にする |
| CSV・独自テキストなど | デバイス側で JSON にする |

バイナリパーサーが Harvest Data や Funnel に効くのは、UDP / TCP で送った場合だけです。HTTP で送るデバイスは、デバイス側で JSON にして送ります。

キー名が `temp` `humi` `co2` でないデバイスでも進められます。各 HO で「自分のデータに合わせて直すところ」を示します。

| HO | JSON 以外が来たとき | キー名・キー数が違うとき | 自分で直すところ |
|---|---|---|---|
| HO1 | `{"payload":"<Base64>"}` は自動で戻す。JSON でない文字列は `raw` 列に入り、止まらない | 列が自動で増える | なし |
| HO2 | payload は自動で戻す。読めないデータはセンサー列が空になるが、元のデータは `content` 列に残る | センサー列は temp / humi / co2 の決め打ち | プロンプトとテーブルの列名を自分のキーに |
| HO3 | Funnel (送信データ形式 JSON) が受け付けない (デバイスにエラーが返る) | `data` 列は JSON のまま入る | ビューを作るプロンプトのキー名 |

### SORACOM 側の構成について (HO1〜HO3 共通)
- デバイスは、SORACOM の Unified Endpoint にデータを送ります。Unified Endpoint は、SIM グループで有効にしているサービス (Harvest Data、Funnel など) のすべてにデータを転送します ([Unified Endpoint を利用して Funnel と Harvest Data にデータを送信する](https://users.soracom.io/ja-jp/docs/unified-endpoint/funnel-and-harvest/))
- そのため、HO3 は HO1・HO2 と同じ SIM グループに Funnel を**追加**する形で始められます。デバイスの設定は変えずに、Harvest Data への保存 (HO1・HO2) と Funnel での転送 (HO3) を並行して動かせます。本検証でも両方を同時に動かし、HO2 のテーブルと HO3 のビューの中身が一致することを確かめました (HO3「本検証の結果」)
- Funnel が転送するのは、設定したあとに届いたデータだけです。それまでに Harvest Data に貯まっている過去のデータが要るなら、HO1・HO2 の方式でさかのぼって取り込みます。Harvest Data のデータ保持期間は標準 40 日、データ保持期間延長オプションで 731 日です
- HO1〜HO3 のどれも、デバイスがインターネットに出る必要はありません。SIM グループで Private Garden を有効にすると、デバイスからインターネットへの直接アクセスを止め、Harvest Data や Funnel などの SORACOM のサービスにだけ送れるようにできます ([Private Garden 機能を使用する](https://users.soracom.io/ja-jp/docs/vpg/use-private-garden/))

### 可視化と共有について
データを見るのは Google スプレッドシート (HO1〜HO3。HO2・HO3 では Connected Sheets) と Data Studio (HO3・HO4) です。Data Studio は、2026 年 4 月に Looker Studio から名称が変わったサービスです ([リリースノート](https://docs.cloud.google.com/looker/docs/studio/release-notes))。

HO3 では両方を使います。スプレッドシートに慣れた人がピボットテーブルでその場の分析をするなら Connected Sheets、決まった形のダッシュボードをチームで見るなら Data Studio、という使い分けを想定しています。

Google Workspace を使っていれば、スプレッドシートも Data Studio のレポートも、組織のアカウントや Google グループを指定して共有できます。管理者が設定した共有ポリシー (組織外への共有の制限など) もそのまま効くので、閲覧者のためのユーザー管理を別に作る必要はありません ([Data Studio のレポートの共有](https://docs.cloud.google.com/looker/docs/studio/ways-to-share-your-reports))。

閲覧者に BigQuery の権限が要るかどうかは、使い方で変わります。

| 使い方 | 閲覧者に BigQuery の権限 | 説明 |
|---|---|---|
| Connected Sheets を共有し、閲覧者は見るだけ | 不要 | シートに取り込まれた結果は見られる。データの更新はできない |
| Connected Sheets で閲覧者にもデータを更新させる | 必要 | 閲覧者に **BigQuery ジョブユーザー** (プロジェクト) と **BigQuery データ閲覧者** (データセット) を付ける (HO3 手順 8) |
| Data Studio のデータソースが「オーナーの認証情報」(既定) | 不要 | オーナーの権限でクエリが走る |
| Data Studio のデータソースが「閲覧者の認証情報」 | 必要 | 閲覧者ごとの権限でクエリが走る。権限がない人にはデータが表示されない |

公式の説明: [Connected Sheets](https://docs.cloud.google.com/bigquery/docs/connected-sheets)、[Data Studio のデータの認証情報](https://docs.cloud.google.com/looker/docs/studio/data-credentials-article)

閲覧者が多いときは、個人ではなく Google グループに権限を付けると管理が楽です。

---


## 付録：HO1〜HO3 の比較
| | HO1 Harvest → Sheets | HO2 Harvest → Cloud Run → BigQuery | HO3 Funnel → Pub/Sub → BigQuery |
|---|---|---|---|
| 始めやすさ | Google アカウントだけ | Google Cloud のプロジェクトが要る | Google Cloud のプロジェクトが要る |
| データの流れ | プル型 (GAS が SORACOM API で取りに行く) | プル型 (Cloud Run functions が SORACOM API で取りに行く) | プッシュ型 (Funnel が Pub/Sub に送り込む) |
| コード | GAS (AI に書かせる) | Python (AI に書かせる) | ビューの SQL だけ (Gemini に書かせる) |
| データの鮮度 | トリガーの間隔ぶん遅れる | Scheduler の間隔ぶん遅れる (1 時間) | 届いてから約 1〜2 秒 (本検証) |
| 1 回の実行時間の上限 | 6 分 (Apps Script) | 60 分 (Cloud Run のリクエストのタイムアウト) | 取り込みの処理を自分で動かさない |
| 置き場所の上限 | 2,000 万セル / ファイル | 気にしなくてよい | 気にしなくてよい |
| 過去データ | Harvest Data から遡って取れる | Harvest Data から遡って取れる | 設定後に届いたデータだけ |
| 運用すること | トリガー、スクリプト プロパティの管理 | 関数・スケジュール・シークレット | サービスアカウントキー (SORACOM 側で保管) |
| 認証情報の置き場所と権限 | SAM ユーザーの認証キーをスクリプト プロパティに。権限は Harvest Data の読み取りだけ | 同じ認証キーを Secret Manager に。関数のサービスアカウントは必要な権限だけ | サービスアカウントのキーを SORACOM の認証情報ストアに。権限はトピック 1 つへの送信だけ。デバイスにはクラウドの認証情報を持たせない |

## ディレクトリ構成
| パス | 中身 |
|---|---|
| `hoN-*/README.md` | 各ハンズオンの手順 |
| `hoN-*/src/` | 検証で使ったコード・SQL と、AI に頼むときのプロンプト (`prompt.md`) |
| `hoN-*/images/` | 手順の画面 |
| `ho4-bqml-forecast/data/` | HO4 のサンプルデータ (室内の環境センサーの 40 日分) |

## 注意
- 本リポジトリの内容は 2026 年 12 月時点の検証にもとづきます。各サービスの画面・仕様・料金は変わることがあります。最新の情報は各公式ドキュメントで確認してください
- 作ったリソースには料金がかかるものがあります。少量のデータでも、すべてが無料枠に収まるわけではありません (HO3 の Pub/Sub のサブスクリプションや、東京リージョンの Cloud Storage など)。試し終わったら、各ハンズオンの「費用と片付け」に沿って削除してください

## ライセンス
[MIT License](LICENSE)
