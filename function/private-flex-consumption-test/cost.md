# コスト見積もり (japaneast, 従量課金の定価)

Azure Retail Prices API (2026-12-15 取得) の USD 定価。円は同 API の JPY 価格から逆算した **1 USD ≒ 159 円** で換算。
税抜・無料枠のみ考慮、割引なし。

## 時間あたり (全リソース起動中)

| リソース | 数量 | 単価 (USD) | USD / 時 | 円 / 時 |
| --- | --- | --- | ---: | ---: |
| Azure Firewall **Basic** (デプロイ時間) | 1 | 0.395 / h | 0.395 | 62.8 |
| ビルド VM B2s (Linux) | 1 | 0.0544 / h | 0.054 | 8.7 |
| Private Endpoint (Function 1 + Storage blob/queue/table 3) | 4 | 0.01 / h ※ | 0.040 | 6.4 |
| Public IP Standard (Firewall 用 + Firewall 管理用) | 2 | 0.005 / h | 0.010 | 1.6 |
| Standard SSD E4 (VM OS ディスク 30GB) | 1 | 2.777 / 月 | 0.004 | 0.6 |
| Private DNS ゾーン | 4 | 0.50 / ゾーン月 | 0.003 | 0.4 |
| **合計 (固定費)** | | | **≒ 0.51** | **≒ 80** |

※ Private Endpoint は API で取得できなかったため公開価格 ($0.01/h + $0.01/GB) を使用。

## 従量 (今回の使い方ではほぼ 0)

| リソース | 見込み | 費用 |
| --- | --- | --- |
| Flex Consumption (On Demand) | 5 分毎 × 1 秒 × 2GB = 約 580 GB-s/日。無料枠 (月 100,000 GB-s / 250,000 実行) 内 | 0 |
| Firewall データ処理 ($0.065/GB) | API 応答 + apt / PyPI / Azure CLI で 1GB 未満 | 〜$0.07 |
| Log Analytics 取り込み ($3.34/GB、月 5GB 無料) | Firewall + 関数ログで 〜0.1GB/日 | 〜0 (無料枠内) |
| Storage (LRS) | JSON 数 KB × 288/日 + Zip 数 MB | 〜0 |

## 期間別

| 期間 | USD | 円 |
| --- | ---: | ---: |
| 1 時間 | 0.51 | 約 80 |
| **検証 1 日 (24h 放置込み)** | **約 12** | **約 1,950** |
| 作業 8 時間だけ起動 → destroy | 約 4 | 約 650 |
| 1 か月放置 (消し忘れ) | 約 370 | **約 59,000** |

- **約 78% が Azure Firewall**。止める手段がない (Basic は CLI で deallocate はできるが手間) ので、**検証が終わったら `terraform destroy`**。
  再作成は `terraform apply` で 15〜20 分 (Firewall が約 10 分)。
- VM は JST 23:00 に自動シャットダウン (止まっている間は VM 本体 0.054/h が掛からない。ディスクは掛かる)。
- パターン切り替え (`terraform apply -var ...`) は Function / NSG / Storage の設定変更だけで追加費用なし。
  `pe_nsg != off` で NSG が 1 つ増えるが NSG は無料。
