# AGENTS.md — __DISPLAY_NAME__

本プロジェクトは `android-devkit`（`__DEVKIT_REPO__`）の標準構成をベースにしています。

## 1. プロジェクト概要

- **アプリ名**: __DISPLAY_NAME__ (`__PACKAGE_NAME__`)
- **言語・フレームワーク**: Kotlin / Jetpack Compose (Material 3) / Gradle Version Catalog (`gradle/libs.versions.toml`)
- **アプリ内アップデート**: `__UPDATER_GROUP_ID__:android-updater`（オンデマンド確認・SHA-256 検証付き）

## 2. ビルド・テスト・リリース

```bash
android-dev build debug
android-dev install debug
android-dev release v1.0.0
```
