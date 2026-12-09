# 手順書コマンドの修正記録

`yum.md`（RHEL Yum取得手順）と `rhel.md`（RHEL パッチ適用手順）について、元手順から変更した箇所を記録する。

## 初版（取り込み時）

- コマンドは変更していない。
- 環境固有の情報（ホスト名、IPアドレス、組織名、文書名、作業場所など）は、汎用表記やプレースホルダ（`<yumサーバ名>`、`<yumサーバIP>`、「依頼元」、「運用窓口」など）に置き換えた。
- 元資料の文字が欠けていた箇所は、文脈から補った。

## 修正一覧

| No | 対象 | 項番 | 種別 | 概要 |
|---|---|---|---|---|
| Y-1 | yum.md | 2-4a（新設） | レビュー指摘 | 取得前に、必要容量と空き容量を確認するコマンドを追加 |
| Y-2 | yum.md | 2-4a（新設） | レビュー指摘 | 容量が足りない場合の想定対処を追加 |
| Y-3 | yum.md | 2-5 | レビュー指摘 | 取得中の容量監視と、中止する基準を追加 |
| Y-4 | yum.md | 1-10 | レビュー指摘 | 取得先がOS領域にないことを確認する項目を追加 |
| Y-5 | yum.md | 2-3 | 依頼・実機検証で発見 | 各変数の参考値をコメントで追記。`RELEASEVER` はマイナー版まで指定する（例：`10.2`）ことを明記 |
| R-1 | rhel.md | 2-16 | レビュー指摘 | コンソールからの停止・起動をやめ、`sudo systemctl reboot` に変更 |
| R-2 | rhel.md | 2-14 ① | 実機検証で発見 | `dnf history list` に `-q` を追加 |
| R-3 | rhel.md | 2-14 確認内容 | 実機検証で発見 | Altered 欄の `EE` と `grub2-probe` エラーの扱いを追記 |
| R-4 | rhel.md | 2-18 | 実機検証で発見 | `dnf needs-restarting -s` に `-q` を追加 |
| R-5 | rhel.md | 2-7 | 実機検証で発見 | `repoinfo` に `--refresh` を追加。Repo-revision が今回公開した世代と一致することを確認項目に追加 |

---

## Y-1〜Y-4：Yum取得時の容量枯渇対策（yum.md）

**指摘**

> 項番2-5のコマンドは旧版も取得するため、OS領域が足りなくなってOSごと停止するおそれがある。空き容量をコマンドで確認するか、想定対処を準備すべき。

**実機での確認結果（2026-12-09、RHEL 10 の RHUI repo、`RELEASEVER='10'` の場合）**

| repo | 旧版を含む全件（2-5の取得量） | 最新版のみ |
|---|---|---|
| rhel-10-baseos-rhui-rpms | 59.0 GiB（17,016件） | 1.5 GiB |
| rhel-10-appstream-rhui-rpms | 76.7 GiB（33,006件） | 7.9 GiB |

指摘どおり、取得量は最新版のみの場合の10倍前後になる。2つのrepoを合わせると約136GiBになり、OS領域（`/` 2GiB、`/var` 10GiB）はもちろん、128GBのデータディスクにも収まらない。

`RELEASEVER='10.2'`（Y-5）にしても、BaseOS 53GiB と AppStream 63GiB で約116GiBが必要になる。サンドボックスではデータディスクを256GBに広げて検証した。

**修正内容**

- **Y-1（2-4a 新設）**：repoごとに必要量（全RPMのサイズ合計に10%を加えた値）を、取得先と `/var` の空き容量と比べ、`CAPACITY=OK/NG` を出力する。

  ```bash
  need=$(sudo dnf -q --releasever="$RELEASEVER" --repoid="$REPO_ID" repoquery --qf '%{size}\n' | awk '{s+=$1} END{printf "%.0f", s*1.1}')
  avail=$(df -B1 --output=avail -- "$STAGE" | tail -n 1)
  var_avail=$(df -B1 --output=avail -- /var | tail -n 1)
  printf "stage_fs=%s need=%dGiB avail=%dGiB var_avail=%dGiB\n" "$(findmnt -n -o TARGET -T "$STAGE")" $((need>>30)) $((avail>>30)) $((var_avail>>30))
  if [ "$need" -lt "$avail" ]; then echo "CAPACITY=OK"; else echo "CAPACITY=NG"; fi
  ```

  - 確認内容：`stage_fs` がOS領域でないこと、`CAPACITY=OK` であること、`/var` に2GiB以上の空きがあること。
  - NGの場合は2-5を実行しない。
- **Y-2（2-4a 想定対処）**：容量が足りない場合の選択肢として、「取得領域の拡張」「repoごとに分けて取得」「`--newest-only` の採用（別途の検証と承認が必要）」を表にまとめた。
  - `--newest-only` は単純な解決策にならない。`--download-metadata` は上流のメタデータ（旧版も載っている）をそのまま置くため、ミラーにないRPMがメタデータに載る不整合が起きる。実機でも、`--newest-only` で作ったミラーをクライアントが参照すると `Repo-size 59G / 77G` と表示され、実際にあるRPM（約10GB）と一致しなかった。
- **Y-3（2-5）**：取得中は別の端末で `watch -n 60 "df -h ...; du -sh ..."` を実行し、容量を監視する。取得先の空きが10%未満、または `/var` の空きが1GiB未満になったら、`Ctrl+C` で中止する。
- **Y-4（1-10）**：STAGE・OLD・FAILEDがOS領域ではなく、公開領域と同じデータ用ファイルシステム上にあることを確認項目に加えた。

---

## R-1：再起動方法の変更（rhel.md 2-16）

**指摘**

> 項番2-16の「コンソール上からの停止・起動」は、カーネル更新直後などでシャットダウン処理が長引くと、90秒で強制的に電源が切れ、ファイルシステムが壊れるリスクがある。`sudo systemctl reboot` とすべき。

**修正内容**

| | 変更前 | 変更後 |
|---|---|---|
| 項番名 | VM停止・起動 | OS再起動 |
| 方法 | 別シート「VM停止・起動」で、クラウドコンソールから停止・起動 | 再起動前の状態を記録した後、`sudo systemctl reboot` |
| 追加コマンド | なし | `echo "=== BEFORE REBOOT ==="; uname -n; date; who -b; uname -r; sudo grubby --default-kernel` |
| 再接続できない場合 | 再起動を繰り返さずエスカレーション | 10分程度で再接続できなくても、コンソールから強制停止しない。シリアルコンソールなどで進み具合を確認してエスカレーションする。コンソールからの停止は最後の手段とし、了承を得てから行う |

全体フロー表の2-16〜2-17の行も合わせて修正した。

**実機での確認結果**：rhel102で `sudo systemctl reboot` を実行し、約40秒で再接続できた。新カーネル（6.12.0-264.24.1.el10_3）で起動し、failedのサービスは0件だった。

---

## R-2〜R-4：実機検証で見つかった出力の問題（rhel.md）

Azure の RHUI イメージなど、subscription-manager プラグインが入った環境では、dnf を実行するたびに標準出力の先頭へ次の5行が出る。

```text
Updating Subscription Management repositories.
Unable to read consumer identity

This system is not registered with an entitlement server. You can use "rhc" or "subscription-manager" to register.

```

| No | 項番 | 変更前 | 変更後 | 理由 |
|---|---|---|---|---|
| R-2 | 2-14 ① | `sudo dnf history list \| head -n 5` | `sudo dnf -q history list \| head -n 5` | `head -n 5` で上の5行だけが表示され、履歴ID（`<ID>`）を確認できなかった |
| R-3 | 2-14 確認内容 | なし | Altered 欄の `EE` と `grub2-probe` エラーの扱いを追記 | 実機で kernel 導入時に `grub2-probe: error: ... disk 'lvmid/...' not found.` が出て、履歴に `EE` が付いた。`grubby --default-kernel` が新カーネルを指しており、再起動後も新カーネルで起動したため影響はない |
| R-4 | 2-18 | `sudo dnf needs-restarting -s` | `sudo dnf -q needs-restarting -s` | 確認内容は「何も表示されないこと」だが、上の5行が必ず出るため判定できなかった |

## Y-5：取得するマイナー版の固定（yum.md 2-3）

**依頼**

> 項番2-3のリポジトリ指定に、どのような値を入れるか参考値をコメントで追記してほしい。

**実機検証で見つかった問題**

最初の検証では `RELEASEVER='10'` で取得した。RHUIはメジャー版だけを指定されると「最新のマイナー版」を返すため、10.2のメンバサーバにRHEL 10.3のパッケージが混ざった。

- パッチ適用手順の2-9（`upgrade --security`）では、候補のほぼ全てが `el10_3` だった。`redhat-release` は10.2のまま。
- 適用したrhel102では、カーネルなどが10.3のものになった（検証後に作り直した）。

| RELEASEVER | BaseOS | AppStream | el10_3 のパッケージ | 最新 kernel-core |
|---|---|---|---|---|
| `10` | 59.0 GiB | 76.7 GiB | 2,357件 | 6.12.0-264.24.1.el10_3 |
| `10.2` | 53.0 GiB | 63.2 GiB | 0件 | 6.12.0-211.74.1.el10_2 |

**修正内容**

コマンドは変えず、2-3の各変数の下にコメントで参考値を追記した。

```bash
REPO_ID='<実在する承認済みrepo ID>'
#   例（Azure RHUI, RHEL10）: rhel-10-baseos-rhui-rpms / rhel-10-appstream-rhui-rpms
#   例（Azure RHUI, RHEL8）  : rhel-8-for-x86_64-baseos-rhui-rpms / rhel-8-for-x86_64-appstream-rhui-rpms
#                             （EUS系統は rhel-8-for-x86_64-baseos-eus-rhui-rpms 等）
#   ※1回に1件だけ指定する。実在確認: dnf repolist --all | grep -E 'baseos|appstream'
RELEASEVER='<取得対象のreleasever>'
#   例: '10.2'（RHEL10.2固定）/ '8.8'（RHEL8.8固定。EUS系統repoが必要）
#   ※'10' や '8' のようにメジャー版だけを指定すると「最新マイナー版」が返り、
#     次のマイナー版（例: 10.3）のパッケージが混在する。現行マイナー版を維持する場合は必ずマイナー版まで指定する。
STAGE=...（以下、STAGE／LIVE／OLD／FAILED／LOGFILE／NEW にも参考パスと注意点を追記）
```

**残る注意点**

- `RELEASEVER='10.2'` で取得できる内容の最新ビルドは2026-11-04で、10.3の公開後は更新が止まっている。10.2のままセキュリティ修正を受け続けるにはEUSのrepoが必要だが、今のRHUI証明書ではEUSのパスが403になる。EUSに対応したイメージや契約が必要。
- マイナー版を上げるとき（例外適用）は、`RELEASEVER` を変更先のマイナー版（例：`10.3`）にして取得・公開する。

## R-5：参照repoの確認でキャッシュを更新する（rhel.md 2-7）

**実機検証で見つかった問題**

yumリポジトリサーバで公開内容を入れ替えた直後に2-7を実行すると、`Repo-size` が入れ替え前の値（59G／77G）のまま表示された。2-7には `--refresh` がないため、メンバサーバに残っていた旧世代のメタデータのキャッシュを表示していた。2-9以降は `--refresh` 付きなので、新しい世代が使われる。

| | 変更前 | 変更後 |
|---|---|---|
| コマンド | `sudo dnf --releasever="${REL:?}" --disablerepo='*' --enablerepo="${REPOS:?}" repoinfo` | `sudo dnf --releasever="${REL:?}" --disablerepo='*' --enablerepo="${REPOS:?}" --refresh repoinfo` |
| 確認内容 | Repo-id、Repo-status、Repo-baseurl | 左の3項目に加え、Repo-revision が今回公開した世代（Yum取得手順の3-3で記録した `<revision>`）と一致すること |

## 実機での実行結果（2026-12-09）

### yum.md（yum01、`RELEASEVER='10.2'`、BaseOS と AppStream の両方）

| 項番 | 結果 |
|---|---|
| 1-4〜1-10 | 問題なし |
| 2-3、2-4 | 問題なし（取得元URLは `.../rhui/10.2/...`） |
| 2-4a | `CAPACITY=OK`（必要量は BaseOS 58GiB、AppStream 69GiB。空きは241GiB） |
| 2-5 | 両repoとも `dnf_exit=0`、`tee_exit=0`。BaseOS 54GB（7,511件）、AppStream 64GB（14,618件）。取得ログに失敗・署名エラーなし |
| 3-1〜3-9 | `repomd.xml` に updateinfo、comps、productid が揃っていた。`rpmkeys --checksig` は全件OK（NGは0件）。ローカル読取は `local_read_exit=0`。SELinux ラベルは `httpd_sys_content_t` |
| 4-1〜4-8 | 旧公開分を OLD へ退避し、検証した NEW を LIVE へ移動した。inode と SHA-256 が検証時と一致し、NEW は残っていない |
| 4-9 | `HTTP=200`、`curl_exit=0`、`cmp_exit=0` |
| 5-1 | httpd は稼働中で、新しいエラーなし |

サンドボックスで読み替えた点：

- 公開領域は `/repo` ではなく `/var/www/html/mirror`。
- STAGE、OLD、FAILED は、公開領域と同じファイルシステム上の `/var/www/html/mirror/.work/{stage,old,failed}` に置き、httpd で非公開（403）にした。
- 2-5 の取得時間：
  - B1ms では約22MB/s で、2時間弱かかる見込みだった。VM のディスク帯域が上限だった（I/O 待ちが82%）。
  - yum01 を E2bds_v5 に、ディスクを Premium SSD に変え、`/etc/dnf/dnf.conf` に `max_parallel_downloads=10` を設定した。
  - さらに BaseOS 側だけ `--setopt=cachedir=/var/cache/dnf-baseos` を付けて、2つのrepoを並行で取得した。dnf はキャッシュごとにロックを取るため、キャッシュを分けないと並行で動かない。
  - これで約71MB/s になり、両repoとも約35分で取得できた。並行取得は検証を速くするためだけの措置で、手順書のコマンドは変えていない。
- 取得を途中で止めて再開したため、取得ログには `[SKIPPED] ... Already downloaded` が出る。dnf は手元のファイルのチェックサムが一致したものだけをスキップする。件数（取得とスキップの合計）が全件と一致することと、3-5の署名確認が全件OKであることを確認した。

### rhel.md（rhel102、作り直した RHEL 10.2、`TXN=(upgrade --security)`）

| 項番 | 結果 |
|---|---|
| 2-2〜2-8 | 問題なし（2-7 は R-5 のとおり、`--refresh` 後に新しい世代の revision と一致） |
| 2-9 | インストール5件、更新35件（134MB）。**el10_3 のパッケージは0件**。kernel-core は 6.12.0-211.74.1.el10_2 |
| 2-10、2-11 | `Complete!`、`EXIT_CODE=0`（`grub2-probe` のメッセージは R-3 のとおり） |
| 2-14 | `Return-Code: Success`。OS は 10.2 のまま。インストール済みの el10_3 パッケージは0件。`dnf check` は問題なし |
| 2-15 | `EXIT_CODE=1`（再起動が必要） |
| 2-16 | `sudo systemctl reboot` で約40秒後に再接続できた |
| 2-17 | 新カーネル 6.12.0-211.74.1.el10_2 で起動。failed のサービスは0件 |

参考：最初に `RELEASEVER='10'` で取得したミラーに対して実行したときは、更新128件のほぼ全てが el10_3 だった。rhel102 は検証後に作り直した。

## 修正していないが、実機検証で確認した注意点

- **2-11 の `-y` 禁止**：今回は標準入力から `y` を渡して実行し、`-y` は使っていない。
