# 既存の RSpec を CyberTrain 実装に対して走らせる（設計）

日付: 2026-12-11 / 対象: cybertrain-rails（+ CyberTrain 本体の不足分）

## 目的

Rails アプリの既存機能（例: `/articles`）を `app/ctrain` に書き直したとき、
Rails 時代の request spec / system spec を**書き換えずに**（タグを付ける程度で）
CyberTrain 実装に対して走らせ、同じ振る舞いであることを確かめられるようにする。

## 現状（調査結果）

- cybertrain-rails には Minitest 向けの `Cybertrain::Rails::TestHelper` がある。
  include すると、テストプロセスごとに `cybertrain server`（`CYBERTRAIN_ENV=test`、
  空きポート）を一度だけ起動し、そのクラスのトランザクションテストを切る。
- RSpec 向けの入口はない。`setup` / `use_transactional_tests` は rspec-rails の
  example group にもあるので部品は流用できる。
- 既存 spec をそのまま CyberTrain に向けると壊れる点:
  1. **トランザクション**: rspec-rails 既定の `use_transactional_fixtures` で
     作ったレコード（FactoryBot 含む）は未コミットで、別プロセスの CyberTrain から
     見えない。切ると今度は行が残り、後続の（トランザクションの）spec に漏れる。
  2. **CSRF**: Rails の test 環境は forgery protection が無効だが、
     `CYBERTRAIN_ENV=test` の `cybertrain server` は CSRF を検査する
     （無効にするのは `cybertrain test` だけ）。トークンなしの `post` が 403 になる。
     → CyberTrain 本体の不足。
  3. **時刻**: `travel_to` / `freeze_time` は Rails プロセスの時計しか動かさない。
     CyberTrain には `Cybertrain::Clock.travel_to` があるが外から動かす手段がない。
     → CyberTrain 本体の不足。
  4. Rails 内部を覗く spec（`assigns`, `render_template`, `session[...]`,
     `expect_any_instance_of(SomeController)`）は原理的に通らない。
     メールの `ActionMailer::Base.deliveries`、`have_enqueued_job` も CyberTrain
     側の送信・ジョブは見えない。→ 本設計では README に「通らないもの」として明記。

## 設計

### 1. RSpec 統合（cybertrain-rails）

```ruby
# spec/rails_helper.rb
require "cybertrain/rails/rspec"
```

- `cybertrain: true` メタデータの付いた example group に `TestHelper` を include
  （request / system / feature spec など、`type` は問わない）。
  - 最初の該当 example の前にサーバを起動（既存の `start_server`）。
  - その group のトランザクションを切る。
- 既存 spec にはファイル単位・ディレクトリ単位でタグを付けられるよう、README で
  `define_derived_metadata(file_path: %r{spec/requests/articles}) { |m| m[:cybertrain] = true }`
  の例を示す（既存 spec 本体は触らない）。

### 2. 後片付け（cybertrain-rails、RSpec と Minitest 共通）

- 該当 example / test の後で、全テーブルの行を削除する（外部キーは
  `disable_referential_integrity` で一時無効）。除外: `schema_migrations`,
  `ar_internal_metadata`, `cybertrain_*`（ジョブ・キャッシュ等は CyberTrain が稼働中に使う）。
- 設定: `Cybertrain::Rails::TestHelper.cleanup = :deletion`（既定） / `nil`
  （DatabaseCleaner 等を自分で使う場合）/ 除外テーブルの追加。
- fixtures は非トランザクション時に Rails が毎回入れ直すので、そのまま使える。

### 3. CyberTrain 本体の PR

- **test 環境のサーバは CSRF 既定オフ**: `CYBERTRAIN_ENV=test` で起動した
  アプリケーションは、`config/app.rb` が `csrf` を指定していなければ
  forgery protection を切る（`cybertrain test` と同じ規則、Rails の test 環境と同じ）。
- **test 環境で時計を外から合わせる**: `CYBERTRAIN_ENV=test` かつ
  `CYBERTRAIN_TEST_CLOCK=1` のときだけ、リクエストヘッダ
  `X-Cybertrain-Test-Time: <エポックからのマイクロ秒>` があればそのリクエストの間
  `Clock.travel_during` で時計をその時刻にする（無ければ実時間）。
  本番・開発では一切読まない。

### 4. 時刻の転送（cybertrain-rails）

- `TestHelper` が起動するサーバに `CYBERTRAIN_TEST_CLOCK=1` を渡す。
- テスト中、Rails 側の `Time.now` が実時間から 1 秒以上ずれている
  （= `travel_to` / `freeze_time` 中）とき、プロキシが `X-Cybertrain-Test-Time`
  を付ける。

### 5. 新旧の両方で同じ spec を走らせる（cybertrain-rails）

- `CYBERTRAIN_ROUTES=off` で起動すると `cybertrain` ルートがマッチしなくなり、
  後ろに残した Rails のルート（書き直し前のコントローラ）が答える。
  同じ spec を `CYBERTRAIN_ROUTES=off bundle exec rspec`（Rails 実装）と
  `bundle exec rspec`（CyberTrain 実装）で回して比較できる。
  このときは TestHelper もサーバを起動しない。

## 範囲外（今回はやらない）

- CyberTrain 側メール・ジョブを Rails の matcher から検査すること
- Rails セッションの共有（既存どおり `forward_headers` で代替）
- WebSocket

## テスト

- cybertrain-rails: 既存の Minitest スイートに、rspec-rails を使った fixture アプリで
  `cybertrain: true` の request spec が stand-in サーバに対して通ること、
  トランザクションが切れること、後片付けで行が消えること、
  `CYBERTRAIN_ROUTES=off` で Rails ルートが答えること、時刻ヘッダが付くことを追加。
- CyberTrain: test 環境での CSRF 既定と時計ヘッダのテスト。
