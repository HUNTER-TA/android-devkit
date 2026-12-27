# AGENTS.md — android-devkit

このリポジトリは、複数の Android アプリ（Public / Private 両方）で共通利用できる **ビルド・CI/CD・署名管理・アプリ内アップデート・テンプレート基盤** を提供します。

---

## 1. コンポーネント構成

| パス | 役割 | 配信先 |
| :--- | :--- | :--- |
| `docker/Dockerfile` | 共通ビルド環境（JDK 17 + Android SDK 35 + Gradle 8.11.1 + `adb`） | `ghcr.io/<owner>/android-builder:sdk35` |
| `.github/workflows/reusable-android-{ci,release}.yml` | 各アプリから `uses:` で呼び出す共通 CI / Release ワークフロー | GitHub Actions (`@v1` タグ参照) |
| `libraries/android-updater/` | GitHub Releases 連携アプリ内アップデータ（SHA-256 検証 + Compose M3 UI / `dev.androiddevkit.updater`） | GitHub Pages Maven (`https://<owner>.github.io/android-devkit/maven`) |
| `cli/android-dev` | ローカル統一 CLI（`~/.local/bin/android-dev` へ symlink） | ローカル開発環境 |
| `templates/app-template/` | 新規 Android アプリ標準雛形（Version Catalog & Updater 組み込み済み） | `android-dev new` |
| `templates/versions-master.toml` | 全アプリ共通の推奨バージョン基準表 | `android-dev deps check` |

---

## 2. 変更時の必須ルール（不変条件）

1. **Reusable Workflow の後方互換性を維持する**
   - 既存アプリは `@v1` タグで呼び出すため、`reusable-android-{ci,release}.yml` の既存入力パラメータ名・Secrets 名を破壊的に変更しないこと。新規オプションは必ずデフォルト値付きの任意パラメータとして追加する。
2. **特定個人・ローカル環境へのハードコード禁止**
   - 特定の GitHub アカウント名、ローカル絶対パス、特定アプリ名等をコード・テンプレート・ドキュメントに直書きしないこと。環境依存値は `git remote` / `GITHUB_REPOSITORY_OWNER` / 環境変数から動的解決する。
3. **`android-updater` の軽量性・安全性**
   - OkHttp 等の外部 HTTP ライブラリ依存を追加しないこと（標準 `HttpURLConnection` + `org.json` のみ）。
   - リダイレクト追従時は初期ホスト以外へ `Authorization` ヘッダを絶対に送らないこと。
   - `SHA256SUMS.txt` によるハッシュ検証と、専用 `UpdaterFileProvider`（マニフェスト衝突回避）および `UserManager.isUserUnlocked`（Direct Boot 保護）を維持すること。
   - ライブラリ変更時は必ず `testDebugUnitTest`・`lintDebug`・`assembleRelease` を通過させてから公開する。
4. **Maven リポジトリの過去バージョン保持**
   - `gh-pages` ブランチの `maven/` へ直接追記公開することで、旧バージョン参照中のアプリを壊さないこと。
5. **機密情報の絶対非コミット**
   - Public リポジトリであるため、Keystore・パスワード・PAT 等の機密情報を一切含めないこと。
