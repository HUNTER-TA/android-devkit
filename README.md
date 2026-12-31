# android-devkit

Android アプリの開発・ビルド・テスト・署名・リリース・アプリ内アップデートを統一管理する汎用開発ツールキットです。
フォークまたはクローンするだけで、自身の GitHub アカウント（GitHub Container Registry / GitHub Actions / GitHub Pages Maven）向けにそのまま運用できます。

## 提供コンポーネント

1. **共通 Docker ビルダーイメージ**: `ghcr.io/<owner>/android-builder:sdk35`
   - JDK 17 (Temurin) + Android SDK 35 + Gradle 8.11.1 + `platform-tools` (`adb`)
2. **GitHub Actions Reusable Workflows**:
   - `<owner>/android-devkit/.github/workflows/reusable-android-ci.yml@v1`
   - `<owner>/android-devkit/.github/workflows/reusable-android-release.yml@v1`
3. **アプリ内アップデートライブラリ（AAR）**: `io.github.<owner>:android-updater:2.0.0`
   - パッケージ名: `dev.androiddevkit.updater`
   - Maven URL: `https://<owner>.github.io/android-devkit/maven`
   - 外部 HTTP ライブラリ不要・Public/Private リポジトリ両対応・`SHA256SUMS.txt` 自動検証・Jetpack Compose Material 3 UI カード同梱
4. **統一 CLI（`android-dev`） & 新規アプリ雛形（`templates/app-template`）**

## クイックスタート

```bash
# リポジトリをクローンして CLI を PATH へリンク
git clone https://github.com/<owner>/android-devkit.git
cd android-devkit
mkdir -p ~/.local/bin
ln -sf "$(pwd)/cli/android-dev" ~/.local/bin/android-dev

# 環境診断 & ホスト adb 導入（推奨）
android-dev doctor
android-dev setup-adb

# 新規アプリを作成（--owner / --devkit-repo は git remote から自動検出）
android-dev new my-app --package com.example.myapp --display-name MyApp

# 署名鍵の作成 & ローカル高速署名用の認証情報保存（chmod 600）& GitHub Secrets 登録
android-dev keystore create my-app --save-creds
# 既存鍵の認証情報を後から保存する場合:
android-dev keystore save-creds my-app
android-dev keystore sync my-app

# ワイヤレスデバッグ接続（mDNS 自動検出 / エイリアス保存 / ポート固定化）
android-dev pair <ip:pairing-port> --save pixel7a
android-dev connect pixel7a
android-dev tcpip 5555 --root --save pixel7a

# 高速実機デバッグループ（Release鍵署名Debug APKビルド → 上書きインストール → 起動 → logcat）
android-dev dev --log
# 本番同等 Release (R8込み) で確認したい場合:
android-dev dev --release --log
# ファイル保存で自動リビルド＆実機反映:
android-dev watch

# 単体ビルド・テスト・実機インストール・デバッグ補助
android-dev build debug --signed --fast --daemon
android-dev build release --fast
android-dev install debug-signed --launch
android-dev log -t "MyTag"
android-dev apk info
android-dev screenshot
android-dev daemon status

# リリース（テスト・Lint → タグ作成 → push → GitHub Actions 監視）
android-dev release v1.0.0

# 全アプリの依存バージョン差分チェック
android-dev deps check

# Obtainium インポート用 JSON 出力
android-dev obtainium export -o obtainium-apps.json
```

## フォークして自分の環境で運用する場合

1. 本リポジトリを自分の GitHub アカウントへフォークします。
2. リポジトリ設定（Settings → Pages）で `gh-pages` ブランチを公開対象に設定します。
3. GitHub Actions の `Publish Android Builder Image` と `Test & Publish android-updater Maven Repo` を実行すると、以下が自動的にあなたのアカウント配下へ配信されます：
   - Docker イメージ: `ghcr.io/<your-owner>/android-builder:sdk35`
   - Maven リポジトリ: `https://<your-owner>.github.io/android-devkit/maven` (`io.github.<your-owner>:android-updater`)

## 主な環境変数（任意で上書き可能）

| 環境変数 | 説明 | 既定値 |
| :--- | :--- | :--- |
| `ANDROID_APPS_DIR` | アプリ群を配置する親ディレクトリ | `android-devkit` の親ディレクトリ |
| `ANDROID_DEVKIT_REPO` | Reusable Workflow 等の参照元リポジトリ (`<owner>/<repo>`) | `android-devkit` の `origin` リモートから自動検出 |
| `ANDROID_GITHUB_OWNER` | 既定の GitHub オーナー名 | `ANDROID_DEVKIT_REPO` または `gh` ログインユーザーから自動検出 |
| `ANDROID_BUILDER_IMAGE` | 使用する Docker ビルダーイメージ | `ghcr.io/<owner>/android-builder:sdk35` |
| `ANDROID_GRADLE_CACHE` | 共通 Gradle キャッシュディレクトリ | `~/.cache/android-gradle` |
| `ANDROID_SIGNING_DIR` | Release Keystore 保管ディレクトリ | `~/.config/android-signing` |
| `ANDROID_KEYSTORE_ORG` | Keystore 生成時の既定 `O=` 組織名 | 自動検出されたオーナー名（または `AndroidDev`） |
| `ANDROID_KEYSTORE_DNAME` | Keystore 生成時の既定 Distinguished Name 全体 | `CN=<app>, OU=Release, O=<org>` |
| `ANDROID_DAEMON_IDLE_SECONDS` | オンデマンド Gradle デーモンの自動停止アイドル秒数 | `900`（15 分） |
| `ANDROID_DAEMON_MEMORY` | オンデマンド Gradle デーモンのメモリ上限 | `4g` |
| `ANDROID_USE_DAEMON` | `build`/`test`/`lint` で既定デーモン利用（`true`/`false`） | `false`（`dev` は既定 `true`） |
| `ANDROID_SIGN_DEBUG_WITH_RELEASE` | `true` 時、`debug` ビルドに Release 鍵署名を適用 | 未設定（`false`） |
| `ANDROID_DEV_CONFIG_DIR` | デバイスエイリアス等のローカル設定保存先 | `~/.config/android-dev` |
| `GH_BIN` | 使用する `gh` CLI バイナリのパス | `PATH` 上の `gh` |
