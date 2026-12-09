# 概算コスト

東日本 (japaneast)、従量課金、税抜。単価は Azure Retail Prices API (`https://prices.azure.com/api/retail/prices`, `currencyCode=JPY`) から 2026-12-09 に取得。
月額は 730 時間で換算している。為替やキャンペーンで変わるため目安として見ること。

## 結論

現在の構成 (yum01 は手順書の全件取得のため E2bds_v5 + Premium SSD) の値。

| 状態 | 1 時間 | 1 日 (24h) | 1 か月 (730h) |
| --- | ---: | ---: | ---: |
| **全台起動 (Bastion なし)** | **約 114 円** | **約 2,750 円** | 約 83,500 円 |
| 現状 (rhel88 だけ停止) | 約 108 円 | 約 2,590 円 | 約 78,700 円 |
| 全台停止 (割り当て解除) | 約 26 円 | 約 620 円 | 約 18,800 円 |
| 参考: 全台起動 + Bastion Basic | 約 145 円 | 約 3,490 円 | 約 106,200 円 |
| 参考: yum01 を B1ms + Standard SSD E15 に戻した場合 (全台起動) | 約 79 円 | 約 1,890 円 | 約 57,500 円 |

- 停止 (`az vm deallocate`) しても **ディスクと Public IP の課金は残る**。完全にゼロにするには `terraform destroy`
- 検証で 8 時間起動して残りは停止、を 1 日やると 約 114 × 8 + 26 × 16 ≒ **約 1,330 円**
- yum01 の E2bds_v5 + Premium SSD は、手順書 (`update-commands/yum.md`) の全件取得 (約 116GB) を速くするため。B1ms では VM 側のディスク帯域が上限で約 22MB/s (2 時間弱)、変更後は並行取得と合わせて約 71MB/s (約 35 分)
  - 取得しない期間は B1ms + Standard SSD に戻すと **約 -36 円/h**。戻すには yum01 の割り当て解除が必要 (`vm_sizes.yum` = `Standard_B1ms`、`mirror_disk_type` = `StandardSSD_LRS`)
- ミラー用ディスクは全件取得 (RHEL 10.2 の BaseOS + AppStream で約 116GB) を収めるため 256GB。Azure のマネージドディスクは縮小できないため、128GB に戻すにはディスクの作り直し (`terraform apply -replace=azurerm_managed_disk.mirror` 後にミラー再作成) が必要
- RHEL メンバは japaneast の地域 vCPU クォータ (既定 10) に収めるため 1 vCPU の B1ms。現在 10 / 10 使用中 (停止中の VM も数える)

## 内訳 (全台起動時)

| 項目 | 数量 | 単価 | 1 時間 | 1 日 |
| --- | ---: | --- | ---: | ---: |
| VM Windows B2s (dc01 / win2201) | 2 | 9.93 円/h (Windows ライセンス込み) | 19.86 | 477 |
| VM Windows B2ms (wsus01) | 1 | 18.61 円/h (Windows ライセンス込み) | 18.61 | 447 |
| VM Linux B1ms (rhel88 / rhel102) | 2 | 4.33 円/h | 8.66 | 208 |
| VM Linux E2bds_v5 (yum01) | 1 | 32.30 円/h | 32.30 | 775 |
| RHEL ライセンス (1 vCPU、PAYG) | 2 | 2.29 円/h | 4.58 | 110 |
| RHEL ライセンス (2 vCPU、PAYG、yum01) | 1 | 4.58 円/h | 4.58 | 110 |
| OS ディスク Standard SSD E10 (Windows 127GB) | 3 | 1,527 円/月 | 6.28 | 151 |
| データディスク Standard SSD E10 (WSUS 128GB) | 1 | 1,527 円/月 | 2.09 | 50 |
| データディスク Premium SSD P15 (yum01 ミラー 256GB) | 1 | 6,956 円/月 | 9.53 | 229 |
| OS ディスク Standard SSD E6 (RHEL 64GB) | 3 | 764 円/月 | 3.14 | 75 |
| Public IP Standard (静的) | 6 | 0.80 円/h | 4.77 | 115 |
| **合計** | | | **114.40** | **2,746** |

VM 1 台あたり (VM + ライセンス + ディスク + Public IP):

| VM | 1 時間 | 1 日 |
| --- | ---: | ---: |
| yum01 (E2bds_v5 + RHEL + Premium 256GB) | 約 48.3 円 | 約 1,158 円 |
| wsus01 (B2ms + データディスク) | 約 23.6 円 | 約 566 円 |
| dc01 / win2201 (B2s) | 約 12.8 円 | 約 308 円 |
| rhel88 / rhel102 (B1ms + RHEL) | 約 8.5 円 | 約 203 円 |
| 参考: yum01 (B1ms + RHEL + Standard SSD E15 256GB) | 約 12.6 円 | 約 303 円 |

## 含めていないもの (少額 or 使い方次第)

| 項目 | 単価 | 見込み |
| --- | --- | --- |
| Standard SSD のトランザクション | 0.32 円 / 1 万回 | WSUS 同期・更新インストールで数円〜数十円 |
| インターネット送信 (Azure → 外) | 最初の 100GB/月 無料、以降 約 17.5 円/GB | RDP 画面転送や dnf / WSUS のリクエスト程度なので通常は無料枠内 |
| インターネット受信 (更新のダウンロード) | 無料 | WSUS のコンテンツや RHEL パッケージの取得は課金されない |
| Bastion Basic (`enable_bastion = true` の場合) | 30.23 円/h + Public IP 0.80 円/h | 約 31 円/h、約 745 円/日 |
| B シリーズの CPU クレジット | 追加課金なし | クレジットを使い切ると性能が落ちるだけ (WSUS 同期中は B2ms が詰まることがある) |

## 節約のしかた

```bash
RG=rg-ad-wsus
az vm deallocate --ids $(az vm list -g $RG --query '[].id' -o tsv)   # 使わない時間は止める (約 114 → 26 円/h)
terraform destroy                                                     # 検証が終わったら全部消す (0 円)
```

- 手順書の全件取得が終わったら yum01 を B1ms + Standard SSD に戻す (いちばん高い VM。約 -36 円/h)
- WSUS の検証が終わったら wsus01 だけ先に止める
- RHEL を 1 台で足りる検証なら `rhel_members` を 1 台に減らす (1 台あたり 約 8.5 円/h)
