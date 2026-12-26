package io.github.hunterta.updater

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.UserManager
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File

/**
 * Handles safe APK storage cleanup, install permission check, and OS package installer invocation.
 */
object ApkInstaller {

    private const val UPDATES_SUBDIR = "updates"

    fun isUserUnlocked(context: Context): Boolean {
        val um = context.getSystemService(UserManager::class.java)
        return um?.isUserUnlocked ?: true
    }

    fun resolveUpdatesDir(context: Context): File =
        File(context.cacheDir, UPDATES_SUBDIR).apply { mkdirs() }

    fun createSafeTargetFile(context: Context, rawFileName: String): File {
        val safeName = rawFileName
            .substringAfterLast('/')
            .substringAfterLast('\\')
            .replace(Regex("""[^0-9A-Za-z._-]"""), "_")
            .ifBlank { "update.apk" }
        return File(resolveUpdatesDir(context), safeName)
    }

    fun cleanupOldApks(context: Context, keepFile: File? = null) {
        if (!isUserUnlocked(context)) return
        val dir = File(context.cacheDir, UPDATES_SUBDIR)
        if (!dir.isDirectory) return
        dir.listFiles()?.forEach { file ->
            if (keepFile == null || file.absolutePath != keepFile.absolutePath) {
                runCatching { file.delete() }
            }
        }
    }

    fun canInstallPackages(context: Context): Boolean =
        context.packageManager.canRequestPackageInstalls()

    fun createInstallPermissionIntent(context: Context): Intent =
        Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }

    fun launchSystemInstaller(context: Context, apkFile: File): Result<Unit> = runCatching {
        require(apkFile.isFile) { "APK ファイルが存在しません: ${apkFile.name}" }
        val authority = "${context.packageName}.updater.fileprovider"
        val contentUri = FileProvider.getUriForFile(context, authority, apkFile)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(contentUri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(intent)
    }
}
