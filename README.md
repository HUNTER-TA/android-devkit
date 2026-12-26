# android-devkit

`HUNTER-TA` の Android アプリ開発・ビルド・テスト・署名・リリース・アプリ内アップデートを統一管理する共通基盤リポジトリです。

## 提供コンポーネント

1. **共通 Docker ビルダーイメージ**: `ghcr.io/hunter-ta/android-builder:sdk35`
   - JDK 17 (Temurin) + Android SDK 35 + Gradle 8.11.1 + `platform-tools` (`adb`)
2. **GitHub Actions Reusable Workflows**:
   - `HUNTER-TA/android-devkit/.github/workflows/reusable-android-ci.yml@v1`
   - `HUNTER-TA/android-devkit/.github/workflows/reusable-android-release.yml@v1`
3. **アプリ内アップデートライブラリ（AAR）**: `io.github.hunter-ta:android-updater:1.0.0`
   - Maven URL: `https://hunter-ta.github.io/android-devkit/maven`
   - 外部 HTTP ライブラリ不要・Public/Private リポジトリ両対応・`SHA256SUMS.txt` 自動検証・Jetpack Compose Material 3 UI カード同梱
4. **統一 CLI（`android-dev`） & 新規アプリ雛形（`templates/app-template`）**

## クイックスタート

```bash
# CLI を PATH へリンク
mkdir -p ~/.local/bin
ln -sf /home/hunter/git/android_apps/android-devkit/cli/android-dev ~/.local/bin/android-dev

# 環境診断
android-dev doctor

# 新規アプリを作成
android-dev new my-app --package com.myapp.app --display-name MyApp

# アプリディレクトリ内でビルド・テスト・実機インストール
android-dev build debug
android-dev install debug

# 署名鍵の作成 & GitHub Secrets 登録
android-dev keystore create my-app
android-dev keystore sync my-app

# リリース（テスト・Lint → タグ作成 → push → GitHub Actions 監視）
android-dev release v1.0.0

# 全アプリの依存バージョン差分チェック
android-dev deps check

# Obtainium インポート用 JSON 出力
android-dev obtainium export -o obtainium-apps.json
```
