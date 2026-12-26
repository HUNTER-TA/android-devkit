# __DISPLAY_NAME__

## ローカルビルド

```bash
android-dev build debug
# またはスタンドアロン（android-dev 未導入環境）
./scripts/build-apk.sh debug
```

## アプリ内アップデートと権限について

本アプリは、ユーザーが画面内の「アップデートを確認」ボタンをタップしたときのみ GitHub Releases API へ HTTPS 通信を行います（バックグラウンドでの常時ポーリングは行いません）。ダウンロードした APK は `SHA256SUMS.txt` で整合性検証した上で OS 標準インストーラへ渡します。
