package io.github.hunterta.updater.ui

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.CloudDownload
import androidx.compose.material.icons.filled.ErrorOutline
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.SystemUpdate
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import io.github.hunterta.updater.ApkInstaller
import io.github.hunterta.updater.AppUpdateController
import io.github.hunterta.updater.ReleaseInfo
import io.github.hunterta.updater.UpdateConfig
import io.github.hunterta.updater.UpdateUiState
import java.util.Locale

@Composable
fun rememberAppUpdateController(config: UpdateConfig): AppUpdateController {
    val scope = rememberCoroutineScope()
    return remember(config.owner, config.repo, config.currentVersionName, config.currentVersionCode, config.isPrivateRepo) {
        AppUpdateController(config = config, scope = scope)
    }
}

/**
 * Standard Material 3 card providing on-demand GitHub Releases update check,
 * release notes dialog, progress bar, SHA-256 verification status, and installer trigger.
 */
@Composable
fun UpdateSectionCard(
    controller: AppUpdateController,
    modifier: Modifier = Modifier,
    title: String = "アプリ更新",
) {
    val context = LocalContext.current
    val state by controller.state.collectAsState()
    var releaseNotesDialogTarget by remember { mutableStateOf<ReleaseInfo?>(null) }

    Card(
        modifier = modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surfaceVariant.copy(alpha = 0.5f),
        ),
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(
                        imageVector = Icons.Default.SystemUpdate,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                    )
                    Text(
                        text = title,
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Text(
                    text = "v${controller.config.currentVersionName} (${controller.config.currentVersionCode})",
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            when (val s = state) {
                is UpdateUiState.Idle -> {
                    Text(
                        text = "GitHub Releases (${controller.config.owner}/${controller.config.repo}) から最新バージョンを確認できます。",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(onClick = { controller.checkForUpdates(context) }) {
                            Icon(Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.size(6.dp))
                            Text("アップデートを確認")
                        }
                        OutlinedButton(
                            onClick = {
                                runCatching {
                                    context.startActivity(
                                        Intent(Intent.ACTION_VIEW, Uri.parse(controller.config.releasesWebUrl))
                                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                                    )
                                }
                            },
                        ) {
                            Icon(Icons.AutoMirrored.Filled.OpenInNew, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.size(4.dp))
                            Text("Releases")
                        }
                    }
                }

                is UpdateUiState.Checking -> {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                        Text("最新リリースを確認中...", style = MaterialTheme.typography.bodyMedium)
                    }
                }

                is UpdateUiState.UpToDate -> {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Icon(
                            imageVector = Icons.Default.CheckCircle,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.size(20.dp),
                        )
                        Text(
                            text = "最新バージョンです（最新: ${s.latestTag}）",
                            style = MaterialTheme.typography.bodyMedium,
                        )
                    }
                    OutlinedButton(onClick = { controller.checkForUpdates(context) }) {
                        Icon(Icons.Default.Refresh, contentDescription = null, modifier = Modifier.size(16.dp))
                        Spacer(Modifier.size(4.dp))
                        Text("再確認")
                    }
                }

                is UpdateUiState.UpdateAvailable -> {
                    val release = s.release
                    Text(
                        text = "新しいバージョン ${release.tagName} が利用可能です",
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                        color = MaterialTheme.colorScheme.primary,
                    )
                    release.apkAsset?.let { asset ->
                        val sizeText = if (asset.size > 0) " (${formatSize(asset.size)})" else ""
                        Text(
                            text = "APK: ${asset.name}$sizeText",
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(
                            onClick = { controller.downloadAndInstall(context, release) },
                            enabled = release.apkAsset != null,
                        ) {
                            Icon(Icons.Default.CloudDownload, contentDescription = null, modifier = Modifier.size(18.dp))
                            Spacer(Modifier.size(6.dp))
                            Text("ダウンロード＆更新")
                        }
                        OutlinedButton(onClick = { releaseNotesDialogTarget = release }) {
                            Text("変更点")
                        }
                    }
                }

                is UpdateUiState.Downloading -> {
                    val pctText = s.progress?.let { "${(it * 100).toInt()}%" } ?: ""
                    Text(
                        text = "ダウンロード中 (${s.release.tagName}) $pctText — ${formatSize(s.downloadedBytes)}" +
                            if (s.totalBytes > 0) " / ${formatSize(s.totalBytes)}" else "",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    val progress = s.progress
                    if (progress != null) {
                        LinearProgressIndicator(
                            progress = { progress },
                            modifier = Modifier.fillMaxWidth(),
                        )
                    } else {
                        LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                    }
                }

                is UpdateUiState.Verifying -> {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        CircularProgressIndicator(modifier = Modifier.size(20.dp), strokeWidth = 2.dp)
                        Text("SHA-256 ハッシュを検証中...", style = MaterialTheme.typography.bodyMedium)
                    }
                }

                is UpdateUiState.PermissionRequired -> {
                    Text(
                        text = "APK のインストール権限（提供元不明アプリ）が必要です。設定画面で許可した後、「インストールを実行」をタップしてください。",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(
                            onClick = {
                                runCatching {
                                    context.startActivity(ApkInstaller.createInstallPermissionIntent(context))
                                }
                            },
                        ) {
                            Text("権限設定を開く")
                        }
                        OutlinedButton(
                            onClick = { controller.retryInstall(context, s.release, s.apkFile) },
                        ) {
                            Text("インストールを実行")
                        }
                    }
                }

                is UpdateUiState.ReadyToInstall -> {
                    val verifyLabel = if (s.sha256Verified) "SHA-256 検証済み" else "検証スキップ"
                    Text(
                        text = "${s.release.tagName} のインストーラを起動しました（$verifyLabel）。画面の案内に従い更新を完了してください。",
                        style = MaterialTheme.typography.bodySmall,
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(
                            onClick = { controller.retryInstall(context, s.release, s.apkFile) },
                        ) {
                            Text("インストーラを再起動")
                        }
                        TextButton(onClick = { controller.reset() }) {
                            Text("閉じる")
                        }
                    }
                }

                is UpdateUiState.Error -> {
                    Row(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalAlignment = Alignment.Top,
                    ) {
                        Icon(
                            imageVector = Icons.Default.ErrorOutline,
                            contentDescription = null,
                            tint = MaterialTheme.colorScheme.error,
                            modifier = Modifier.size(20.dp),
                        )
                        Text(
                            text = s.message,
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        OutlinedButton(onClick = { controller.checkForUpdates(context) }) {
                            Text("再試行")
                        }
                        TextButton(
                            onClick = {
                                runCatching {
                                    context.startActivity(
                                        Intent(Intent.ACTION_VIEW, Uri.parse(controller.config.releasesWebUrl))
                                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                                    )
                                }
                            },
                        ) {
                            Text("Releases を開く")
                        }
                    }
                }
            }
        }
    }

    releaseNotesDialogTarget?.let { release ->
        AlertDialog(
            onDismissRequest = { releaseNotesDialogTarget = null },
            title = { Text("${release.title} (${release.tagName})") },
            text = {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .verticalScroll(rememberScrollState()),
                ) {
                    Text(
                        text = release.body.ifBlank { "リリースノートの記載はありません。" },
                        style = MaterialTheme.typography.bodySmall,
                    )
                    Spacer(Modifier.height(8.dp))
                }
            },
            confirmButton = {
                Button(
                    onClick = {
                        releaseNotesDialogTarget = null
                        controller.downloadAndInstall(context, release)
                    },
                    enabled = release.apkAsset != null,
                ) {
                    Text("ダウンロード＆更新")
                }
            },
            dismissButton = {
                TextButton(onClick = { releaseNotesDialogTarget = null }) {
                    Text("閉じる")
                }
            },
        )
    }
}

private fun formatSize(bytes: Long): String {
    if (bytes < 0L) return "不明"
    val kb = bytes / 1024.0
    if (kb < 1024.0) return String.format(Locale.US, "%.1f KB", kb)
    val mb = kb / 1024.0
    return String.format(Locale.US, "%.2f MB", mb)
}
