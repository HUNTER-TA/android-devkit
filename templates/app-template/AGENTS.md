# AGENTS.md — __DISPLAY_NAME__

Android 共通規約は [`/home/hunter/git/android_apps/AGENTS.md`](/home/hunter/git/android_apps/AGENTS.md) を参照してください。

## 1. プロジェクト概要

- **アプリ名**: __DISPLAY_NAME__ (`__PACKAGE_NAME__`)
- **言語・フレームワーク**: Kotlin / Jetpack Compose (Material 3) / Gradle Version Catalog (`gradle/libs.versions.toml`)
- **アプリ内アップデート**: `io.github.hunter-ta:android-updater`（オンデマンド確認・SHA-256 検証付き）

## 2. ビルド・テスト・リリース

```bash
android-dev build debug
android-dev install debug
android-dev release v1.0.0
```
