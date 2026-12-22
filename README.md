# SORACOM × Google Cloud ハンズオン：IoT データを集めて、貯めて、見て、AI で予測する

SORACOM に届いた IoT デバイスのデータを Google Cloud の BigQuery に取り込み、見える化し、SQL だけで予測と異常検知まで進む 4 本のハンズオンです。

## はじめに

### このガイドで作るもの
IoT デバイスが SORACOM に送ったセンサーデータ (温度・湿度・CO2) を、Google のサービスに取り込んで見えるようにします。HO1〜HO3 では取り込み方を 3 段階で変えながら、それぞれの良いところと限界を体験します。HO4 では、貯めたデータを BigQuery の AI 関数で予測・異常検知にかけます。

| # | ハンズオン | 使うもの | ひとことで |
|---|---|---|---|
| [HO1](ho1-harvest-to-sheets/) | Harvest → スプレッドシート | SORACOM Harvest Data、SORACOM API、Google Apps Script、Google スプレッドシート | いつものスプレッドシートで、今日から始める |
| [HO2](ho2-cloudrun-to-bq/) | Harvest → Cloud Run → BigQuery | Cloud Run functions、Cloud Scheduler、Secret Manager、BigQuery | 置き場所を、行数を気にしなくてよい BigQuery に移す |
| [HO3](ho3-funnel-pubsub-bq/) | Funnel → Pub/Sub → BigQuery / Cloud Storage | SORACOM Funnel、Pub/Sub、BigQuery、Cloud Storage、Gemini in BigQuery、Connected Sheets、Data Studio | 取り込みのコードをなくし、届いた瞬間に流れ込ませる |
| [HO4](ho4-bqml-forecast/) | BigQuery の AI 関数で予測・異常検知 | BigQuery (AI.FORECAST / AI.DETECT_ANOMALIES、TimesFM)、Data Studio | SQL だけで「この先どうなるか」「いつもと違う」がわかる |

4 つは順番に積み上がります。HO1 → HO2 で「置き場所」の壁 (セル数・実行時間・シートの重さ) が、HO2 → HO3 で「取り込みの運用」の壁 (コード・スケジュール・重複・鮮度) がなくなり、HO3 → HO4 で「データを見る」から「予測・検知に使う」へ進みます。HO4 は同梱のサンプルデータでも試せるので、HO4 だけ試すこともできます。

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

### 送信データの形について (HO1〜HO3 共通)
いちばん効く準備は、**SORACOM に届いた時点でデータを JSON にしておくこと**です。

| デバイスの送り方 | やること |
|---|---|
| JSON を HTTP などで送る | そのままで OK |
| UDP / TCP で JSON の文字列を送る | SIM グループでバイナリパーサー `@json` を有効にする (HO1 手順 0) |
| 生のバイナリ (バイト列) を送る | バイナリパーサーのカスタムフォーマット (例 `temp:0:int16:/10`) で JSON にする |
| CSV・独自テキストなど | デバイス側で JSON にする |

キー名が `temp` `humi` `co2` でないデバイスでも進められます。各 HO で「自分のデータに合わせて直すところ」を示します。

| HO | JSON 以外が来たとき | キー名・キー数が違うとき | 自分で直すところ |
|---|---|---|---|
| HO1 | `{"payload":"<Base64>"}` は自動で戻す。JSON でない文字列は `raw` 列に入り、止まらない | 列が自動で増える | なし |
| HO2 | payload は自動で戻す。読めないデータはセンサー列が空になるが、元のデータは `content` 列に残る | センサー列は temp / humi / co2 の決め打ち | プロンプトとテーブルの列名を自分のキーに |
| HO3 | Funnel (送信データ形式 JSON) が受け付けない (デバイスにエラーが返る) | `data` 列は JSON のまま入る | ビューを作るプロンプトのキー名 |

---


## 付録：HO1〜HO3 の比較
| | HO1 Harvest → Sheets | HO2 Harvest → Cloud Run → BigQuery | HO3 Funnel → Pub/Sub → BigQuery |
|---|---|---|---|
| 始めやすさ | Google アカウントだけ | Google Cloud のプロジェクトが要る | Google Cloud のプロジェクトが要る |
| コード | GAS (AI に書かせる) | Python (AI に書かせる) | ビューの SQL だけ (Gemini に書かせる) |
| データの鮮度 | トリガーの間隔ぶん遅れる | Scheduler の間隔ぶん遅れる (1 時間) | 届いてから数秒 |
| 置き場所の上限 | 2,000 万セル / ファイル | 気にしなくてよい | 気にしなくてよい |
| 過去データ | Harvest Data から遡って取れる | Harvest Data から遡って取れる | 設定後に届いたデータだけ |
| 運用すること | トリガー、スクリプト プロパティの管理 | 関数・スケジュール・シークレット | サービスアカウントキー (SORACOM 側で保管) |

## ディレクトリ構成
| パス | 中身 |
|---|---|
| `hoN-*/README.md` | 各ハンズオンの手順 |
| `hoN-*/src/` | 検証で使ったコード・SQL と、AI に頼むときのプロンプト (`prompt.md`) |
| `hoN-*/images/` | 手順の画面 |
| `ho4-bqml-forecast/data/` | HO4 のサンプルデータ (室内の環境センサーの 40 日分) |

## 注意
- 本リポジトリの内容は 2026 年 12 月時点の検証にもとづきます。各サービスの画面・仕様・料金は変わることがあります。最新の情報は各公式ドキュメントで確認してください
- 作ったリソースには料金がかかるものがあります。試し終わったら、各ハンズオンの「費用と片付け」に沿って削除してください

## ライセンス
[MIT License](LICENSE)

---
⚠ 社外配布前に人によるレビューが必要 (公開前にこの行を消す)
