# shirobai

shirobaiは、[RuboCop gem](https://github.com/rubocop/rubocop)の一部ルールを
完全互換なRust実装で置き換えることでドロップインでの高速化の可能性を探る試験的gemです。

[English version: README.md](README.md)

> [!WARNING]
> このgemはexperimentalです。RuboCopとの互換性を可能な限り重視していますが、productionコードへ適用した際の不利益については保証しません。

## shirobaiの特徴と存在意義、理念
### RuboCopドロップインであること
formatter、linterの高速化というと全てを新しいインターフェイスで再実装しがちなイメージがありますが、shirobaiはあくまでRuboCopを主人として、
各ルールでASTのwalkなど重くなりがちな箇所をRustで再実装することでその高速化に貢献することを目的とします。

RuboCopの膨大なエコシステム、そして必要に応じて開発者自身がルールを書けるRuboCopのインターフェイスや理念に敬意を抱いており、敵対する意思はありません。

### RuboCop完全互換であること
上記の理念から、shirobaiはRuboCopの各copのspecで担保されている挙動を絶対の正典として扱います。

また、実用時の互換性を担保するために下記リポジトリそれぞれのRuboCop configを用いて実際にlintを行い、その結果が本家RuboCopと相違ないことをテストしています。

- RuboCop
- [Mastodon](https://github.com/mastodon/mastodon)
- [Discourse](https://github.com/discourse/discourse)
- [Redmine](https://github.com/redmine/redmine)
- [fluentd](https://github.com/fluent/fluentd)
- Ruby の標準ライブラリ（[ruby/ruby](https://github.com/ruby/ruby) の `lib/`）

また再実装時にspecで担保されているべきだがされていない疑いがある挙動については本家RuboCopへのcontributeもできたら…という展望がなくもないかもしれない。


### このgemの名前について
shirobaiは日本語話者なら当然わかるでしょう、白バイです。警官であるRuboCopが乗るだけで速くなる、をイメージして命名しました。

## 現状

- **108 cop** を Rust 実装済み（Lint / Layout / Metrics / Naming / Style）。
- **プラグイン cop gem**（共有 native extension 経由でさらに 37 cop、
  cargo build の追加なし）: `gems/shirobai-rspec` が rubocop-rspec の 21 cop を、
  `gems/shirobai-rails` が rubocop-rails の 11 cop を、
  `gems/shirobai-performance` が rubocop-performance の 5 cop を置き換える。
  詳細は `docs/cop-status.md` と各 gem の README を参照。
  以下のセットアップ手順は core gem のみの説明。
- **drop-in 完全互換**を実コーパスで検証済み。
  検証は `benches/parity_diff.sh` で行う。実装済み全 cop について offense
  の位置・メッセージ・autocorrect 後のバイトすべてが stock RuboCop と一致する。
  PENDING autocorrect は許容しない。完全互換に到達できない cop は ship しない方針。
- **実プロジェクトでの速度** — 実 CLI、各プロジェクトの `.rubocop.yml`、
  plugin gem 込み、5 round 中央値:

  | コーパス | files | offenses | stock | shirobai (core のみ) | + plugin gem |
  |---|---|---|---|---|---|
  | Mastodon | 3,206 | 14 | 109.97s | 74.36s (-32.4%) | 63.87s (**-41.9%**) |
  | Discourse | 10,229 | 25 | 179.37s | 121.38s (-32.3%) | 113.59s (**-36.7%**) |
  | Redmine | 1,058 | 10 | 54.56s | 37.21s (-31.8%) | 35.74s (**-34.5%**) |
  | fluentd | 456 | 0 | 5.75s | 6.07s (+5.5%) | 6.27s (+9.0%) |

  「shirobai (core のみ)」列は core gem 単体、「+ plugin gem」列はその上に
  shirobai-rspec / shirobai-rails / shirobai-performance を足した値
  （各 shell は、対象コーパスの config が該当 stock plugin を実際に load する
  ときだけ require する。実ユーザーと同じ入れ方）。
  計測環境: GitHub Actions `ubuntu-latest`（4-vCPU 共有 runner）、
  shirobai は [`2ba4154`](https://github.com/takayamaki/shirobai/commit/2ba4154) 時点
  （RuboCop 1.91.0 / rubocop-rails 2.37.0 / rubocop-performance 1.27.0）。
  各実行はまず stock と shirobai が **同じ offense 集合** を報告することを検証してから、
  同じコードを lint する中央値時間を測る。
  任意のコミットで再実行するには `gh workflow run bench.yml`
  （`.github/workflows/bench.yml`）。

  plugin cop に時間を使うプロジェクトは、core gem 単体では届かない分を
  plugin gem で取り返せる（plugin 依存の大きい Discourse は core -32.3% →
  plugin gem 込み -36.7%。spec の重い Mastodon は shirobai-rspec/-rails で
  9.5 ポイント上乗せ）。Redmine では plugin shell の上乗せは 3 ポイント未満
  （rubocop-rails 2.37 が自前の重い cop を高速化したため）。core gem 単体でも
  ほぼ十分な構成もある。
  fluentd は正直な注意書きで、config がほとんどの default cop を無効化して
  いるため置き換え対象が少なく、native extension の固定ロードコストが削減分を
  わずかに上回る。plugin shell はそこに固定費を足すだけになる。
  cop を絞った config や plugin 比重の小さいプロジェクトでは、まず計測すること。
  shirobai（や plugin gem）を入れれば自動的に速くなるわけではない。

  RuboCop 自身も互換検証には使っているがベンチには含めていない。
  config が `rubocop-internal_affairs` / `rubocop-rake` を要求し、
  かつ rubocop gem 本体の cop がほとんど有効化されていないため。

## 前提条件

> [!IMPORTANT]
> shirobai のネイティブ拡張は Rust で書かれています。
> **x86_64 / arm64 Linux (glibc) と Apple Silicon macOS (arm64-darwin)** では
> `gem install` がビルド済みの platform gem を取得するため、**Rust toolchain は不要です**。
> それ以外のプラットフォームでは `bundle install` 時に `cargo build --release` が走るため、
> **Rust toolchain（stable, 1.88 以上）** がインストール先ホストに必要です。
> [rustup](https://rustup.rs/) 等で事前にインストールしてください。

| | |
|---|---|
| RuboCop | **`= 1.93.0` で hard pin** |
| Ruby | `>= 3.1` |
| Rust | `>= 1.88`（stable）——下記ビルド済み対象では不要 |
| ビルド済み提供 | `x86_64-linux` / `aarch64-linux`（glibc）/ `arm64-darwin`（Apple Silicon）、Ruby 3.1〜4.0 |
| その他プラットフォーム | Linux / macOS（`cargo build --release` が通れば動く。musl や Intel macOS 等） |
| Ruby パーサ | `ruby-prism`（Latest 文法 ≈ Ruby 4.1） |

RuboCop の hard pin は意図的なもの。shirobai は cop の内部挙動をバイト単位
で写しているため、stock の minor 更新でも cop の挙動が微妙にずれうる。黙
って divergence を出すよりインストール時に失敗してほしいので、bump は手動・
意識的に行う。

### サポートする `AllCops/TargetRubyVersion`

shirobai は常に prism の Latest 文法でパースする。prism には 3.3 より前の Ruby の文法が無く、3.3 以降についても shirobai はまだ target version を prism に渡していないためである。
target version に合わせてパースできるようになるまでは、古い target version は「stock RuboCop が最新の Ruby と同じ挙動をする範囲」でのみサポートする。
古い target version では、次の 5 cop が stock と異なる場合がある:

- **Layout/SpaceAroundKeyword** — Ruby 2.7 の `expr in pat`（ワンラインパターンマッチ）を検出するケース
- **Lint/DuplicateMagicComment** — インデントされた `__END__` 行があるファイル
  （3.4 より前の parser はそこで読むのをやめるが、prism は読み進める）
- **Lint/DuplicateMethods** — 素の `it` パラメータを使う block の内側でメソッドを定義・削除（`undef` / `undef_method` / `remove_method`）するケース
  （`it` block は 3.4+ にしか存在しない）
- **Naming/AsciiIdentifiers** — `def self.foo!` / `undef foo!` / `alias foo!` の位置に
  `!` か `?` で終わる非 ASCII メソッド名があるケース（parser gem は 3.0 より前は
  `tIDENTIFIER`、以降の文法では `tFID` としてトークン化し、prism は新しい文法に従う）。
  素の `def foo!` は影響なし。実コードに非 ASCII の `!` / `?` メソッド名は無いので理論上の話
- **Style/IfUnlessModifier** — 条件が `=~` で、左辺が埋め込みをすべて静的な文字列にした
  正規表現リテラル（`if /a#{"b"}/ =~ s`）のケース。3.3 より前の parser gem は通常の
  正規表現リテラルと同じ `match_with_lvasgn` として扱う（offense なし）が、3.3+ の文法と prism はそう扱わない

他の実装済み cop は TargetRubyVersion に依存せず同じ挙動になる。
これらの cop で厳密に target version を効かせたいときは、
設定でその cop だけ shirobai 差し替えを無効化すれば stock がそのまま動く。

## インストール

Gemfile で `rubocop` の隣に追加する:

```ruby
gem "rubocop", "= 1.93.0"
gem "shirobai"
```

その後 `bundle install` を実行する。

### `PLATFORMS` が `ruby` だけの Gemfile.lock に追加するとき

`Gemfile.lock` の `PLATFORMS` を `ruby` だけにして、各マシンが install 時に自分のビルド済み gem を取る運用がある。
そこに shirobai を足すと `ruby` が消え、`bundle lock` を実行したプラットフォームだけが残る。
これは「source 版 gem にだけ依存があり、ビルド済み版には無い」gem を足したときの Bundler の標準挙動で
（shirobai の source 版は `rb_sys` に依存する。nokogiri の `mini_portile2` も同じ形）、shirobai 固有ではない。
`ruby` が消えると、そのプラットフォームでは lock 内の他の gem が source からビルドされ、
他のプラットフォームでは `bundle install --frozen` が失敗する。

shirobai を足した直後に `ruby` を戻す:

```sh
bundle lock --add-platform ruby
bundle lock --remove-platform x86_64-linux   # bundle lock が足したプラットフォーム
```

lock には shirobai の source 版エントリと `rb_sys` が載るが、
各マシンは引き続き自分のプラットフォームのビルド済み gem を取り、`rb_sys` はインストールされない。

全プラットフォームを明示したい場合は、shirobai を足す**前**に
`bundle lock --add-platform x86_64-linux aarch64-linux arm64-darwin` を実行する。
足した後に実行しても、既に載っているプラットフォームには他の gem のビルド済み版が追加されない。

## 使い方

`.rubocop.yml` に `require` を追加する:

```yaml
require:
  - shirobai
```

これだけ。`shirobai/inject.rb` が Rust 実装の各 cop を stock cop と同じ
badge で registry に登録するので、RuboCop 側の cop registry、設定解決、
disable コメント、`--only` / `--except`、`--auto-correct`、ResultCache 等
は何ひとつ変わらず動く。`require:` 以外の `.rubocop.yml` 変更は不要。

## 仕組み

```
┌───────────────────────────────────────────────────────────────────┐
│ RuboCop（Ruby フロントエンド）                                    │
│   Runner → Team → Commissioner → cop インスタンス（ファイル毎）   │
└───────────────────────────────────────────────────────────────────┘
                          │
                          │ Rust 実装の cop が
                          │ stock と同じ badge で登録される
                          ▼
┌───────────────────────────────────────────────────────────────────┐
│ lib/shirobai/cop/<dept>/<name>.rb（Ruby wrapper）                 │
│   - Rust のタプル結果を Parser::Source::Range・offense・           │
│     corrector 呼び出しに変換                                       │
│   - 非 ASCII offset には Shirobai::SourceOffsets を適用            │
│     （prism=byte / parser gem=char の単位差を吸収）                │
└───────────────────────────────────────────────────────────────────┘
                          │
                          │ Dispatch がファイル毎に 1 パス起動
                          ▼
┌───────────────────────────────────────────────────────────────────┐
│ crates/shirobai-core（Rust）                                      │
│   - prism ベースの shared walk: 1 回の AST 走査で全 cop 分の       │
│     解析結果をまとめて生成（rules/bundle.rs）                      │
│   - 各 cop は build_rule() で Rule 実装を公開し、standalone と     │
│     bundle で同一ロジックを駆動（コピー禁止、cargo test で同値担保）│
│ ext/shirobai（magnus ブリッジ）: check_all_bundle を Ruby に公開    │
└───────────────────────────────────────────────────────────────────┘
```

押さえどころ:

- **shared walk**: `Shirobai.check_all(src, token)` がファイル毎に 1 回の
  prism 走査を行い、全 Rust cop の解析結果を一括で生成する。cop を 1 個
  増やしても別個の全ファイル走査は発生しない。
- **同一ロジック・二系統ドライバ**: 各 Rust rule は `build_rule()` で公開
  され、standalone（per-cop fallback）と bundle（shared walk）は同じ実装
  を共有する。等価性は `cargo test` が守る。
- **badge 差し替えによる drop-in**: `inject.rb` の `registry.enlist(klass)`
  により Rust 実装の cop が stock cop と同じ registry スロットを占める。
  RuboCop 側からは stock cop と区別がつかない。

## リポジトリ構成

各ディレクトリに詳細を記した `README.md` がある。

| ディレクトリ | 内容 |
|---|---|
| `lib/shirobai/` | Ruby wrapper、Dispatch、SourceOffsets、inject |
| `crates/shirobai-core/` | Rust 解析コア（per-cop rule + shared walk） |
| `ext/shirobai/` | magnus ブリッジ（cdylib） |
| `benches/` | ベンチマークと parity オラクル |
| `spec/` | RSpec、vendor spec 取り込み、エッジケース parity |
| `vendor/rubocop/` | git submodule、1.93.0 を pin（vendor spec 用） |
| `gems/shirobai-performance/` | プラグイン gem（rubocop-performance cop） |
| `gems/shirobai-rspec/` | プラグイン gem（rubocop-rspec cop） |
| `gems/shirobai-rails/` | プラグイン gem（rubocop-rails cop） |
| `vendor/rubocop-performance/` | git submodule、1.27.0 を pin（プラグイン vendor spec 用） |
| `vendor/rubocop-rspec/` | git submodule、3.11.0 を pin（プラグイン vendor spec 用） |
| `vendor/rubocop-rails/` | git submodule、2.38.0 を pin（プラグイン vendor spec 用） |

## ビルドとテスト

```sh
bundle install
bundle exec rake compile          # cargo build --release + .so を lib/ にコピー
bundle exec rspec                 # Ruby 側: vendor spec + parity spec
cargo test                        # Rust 側: rule 等価性と単体テスト
cargo clippy --all-targets        # 新規警告ゼロをマージ基準とする
```

### Parity チェック（drop-in 互換検証）

まずテスト用コーパスを clone する:

```sh
bin/setup-corpora
```

Mastodon、Discourse、Redmine、fluentd、Ruby の標準ライブラリ（ruby/ruby の `lib/` を sparse checkout）を `.tmp/` に pin 済みコミットで clone する。
`rubocop_source` は `vendor/rubocop` へのシンボリックリンク（git で追跡済み）。

各コーパスに対して parity オラクルを実行する:

```sh
benches/parity_diff.sh .tmp/mastodon
benches/parity_diff.sh .tmp/discourse
benches/parity_diff.sh .tmp/redmine
benches/parity_diff.sh .tmp/fluentd
benches/parity_diff.sh .tmp/stdlib
benches/parity_diff.sh .tmp/rubocop_source
```

各実行では実 `rubocop` CLI を 2 回走らせる
— 一度は `Gemfile.stock`（shirobai なし）、もう一度は `Gemfile.with_shirobai` で —
per-cop / per-offense (`path:line:column:message`) を diff する。
**6 コーパス全部で diff=0 がマージの必須条件**。

### 速度ベンチマーク

```sh
benches/run_e2e.sh .tmp/mastodon 3
```

Mastodon の `.rubocop.yml` を使って in-process で速度を計測する
（cop のオン/オフとパラメータを反映する。plugin gem のインストールは不要）。
各 round で 3 つのモードを実行する:

- **stock** — 全 default cop をそのまま実行
- **removed** — 実装済み cop を全部外した状態（速度の下限）
- **shirobai** — 実装済み cop を Rust 実装に差し替えた状態（実効速度）

スクリプトは compute/cpu/gc の中央値と net win をまとめて出力する。

## Claude Code エージェント向け

このリポジトリは Claude Code で開発されている。プロジェクトルールは
[`.claude/CLAUDE.md`](.claude/CLAUDE.md) を参照。

## ライセンス

MIT。[LICENSE.txt](LICENSE.txt) を参照。
