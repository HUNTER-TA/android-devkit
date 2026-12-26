package io.github.hunterta.updater

import android.content.Context
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.File

sealed interface UpdateUiState {
    data object Idle : UpdateUiState
    data object Checking : UpdateUiState
    data class UpToDate(val latestTag: String, val checkedAtMs: Long) : UpdateUiState
    data class UpdateAvailable(val release: ReleaseInfo) : UpdateUiState
    data class Downloading(
        val release: ReleaseInfo,
        val downloadedBytes: Long,
        val totalBytes: Long,
    ) : UpdateUiState {
        val progress: Float?
            get() = if (totalBytes > 0L) {
                (downloadedBytes.toFloat() / totalBytes.toFloat()).coerceIn(0f, 1f)
            } else {
                null
            }
    }
    data class Verifying(val release: ReleaseInfo) : UpdateUiState
    data class PermissionRequired(val release: ReleaseInfo, val apkFile: File) : UpdateUiState
    data class ReadyToInstall(
        val release: ReleaseInfo,
        val apkFile: File,
        val sha256Verified: Boolean,
    ) : UpdateUiState
    data class Error(val message: String, val detail: String? = null) : UpdateUiState
}

/**
 * Stateful on-demand controller driving check -> download -> SHA-256 verify -> install.
 */
class AppUpdateController(
    val config: UpdateConfig,
    private val scope: CoroutineScope,
) {
    private val mutex = Mutex()
    private val _state = MutableStateFlow<UpdateUiState>(UpdateUiState.Idle)
    val state: StateFlow<UpdateUiState> = _state.asStateFlow()

    fun checkForUpdates(context: Context? = null) {
        if (context != null && !ApkInstaller.isUserUnlocked(context)) {
            _state.value = UpdateUiState.Error("端末のロック解除後にアップデートを確認してください")
            return
        }
        scope.launch {
            if (!mutex.tryLock()) return@launch
            try {
                if (context != null) {
                    ApkInstaller.cleanupOldApks(context)
                }
                _state.value = UpdateUiState.Checking
                val result = GitHubReleaseClient.fetchLatestRelease(config)
                result.fold(
                    onSuccess = { release ->
                        if (isReleaseNewer(release)) {
                            _state.value = UpdateUiState.UpdateAvailable(release)
                        } else {
                            _state.value = UpdateUiState.UpToDate(
                                latestTag = release.tagName,
                                checkedAtMs = System.currentTimeMillis(),
                            )
                        }
                    },
                    onFailure = { e ->
                        _state.value = UpdateUiState.Error(
                            message = e.message ?: "アップデート確認に失敗しました",
                            detail = e.javaClass.simpleName,
                        )
                    },
                )
            } finally {
                mutex.unlock()
            }
        }
    }

    fun downloadAndInstall(context: Context, release: ReleaseInfo) {
        if (!ApkInstaller.isUserUnlocked(context)) {
            _state.value = UpdateUiState.Error("端末のロック解除後にダウンロードしてください")
            return
        }
        val apkAsset = release.apkAsset
        if (apkAsset == null) {
            _state.value = UpdateUiState.Error("このリリースにはインストール可能な APK が含まれていません")
            return
        }

        scope.launch {
            mutex.withLock {
                val appContext = context.applicationContext
                ApkInstaller.cleanupOldApks(appContext)
                val token = config.authTokenProvider()?.trim()?.takeIf { it.isNotEmpty() }
                val targetFile = ApkInstaller.createSafeTargetFile(appContext, apkAsset.name)

                _state.value = UpdateUiState.Downloading(release, 0L, apkAsset.size)
                val downloadResult = GitHubReleaseClient.downloadAsset(
                    asset = apkAsset,
                    targetFile = targetFile,
                    token = token,
                ) { downloaded, total ->
                    _state.value = UpdateUiState.Downloading(release, downloaded, total)
                }

                val apkFile = downloadResult.getOrElse { e ->
                    runCatching { targetFile.delete() }
                    _state.value = UpdateUiState.Error(
                        message = "APK のダウンロードに失敗しました: ${e.message ?: e.javaClass.simpleName}",
                    )
                    return@withLock
                }

                _state.value = UpdateUiState.Verifying(release)
                val verified = verifySha256(release, apkAsset.name, apkFile, token)
                if (verified.isFailure) {
                    runCatching { apkFile.delete() }
                    _state.value = UpdateUiState.Error(
                        message = verified.exceptionOrNull()?.message ?: "SHA-256 検証に失敗しました",
                    )
                    return@withLock
                }
                val isSha256Verified = verified.getOrDefault(false)

                val customInstaller = config.customApkInstaller
                if (customInstaller != null) {
                    val installResult = customInstaller(appContext, apkFile)
                    if (installResult.isSuccess) {
                        _state.value = UpdateUiState.ReadyToInstall(release, apkFile, isSha256Verified)
                        return@withLock
                    }
                }

                if (!ApkInstaller.canInstallPackages(appContext)) {
                    _state.value = UpdateUiState.PermissionRequired(release, apkFile)
                    return@withLock
                }

                ApkInstaller.launchSystemInstaller(appContext, apkFile).fold(
                    onSuccess = {
                        _state.value = UpdateUiState.ReadyToInstall(release, apkFile, isSha256Verified)
                    },
                    onFailure = { e ->
                        _state.value = UpdateUiState.Error(
                            message = "インストーラの起動に失敗しました: ${e.message ?: e.javaClass.simpleName}",
                        )
                    },
                )
            }
        }
    }

    fun retryInstall(context: Context, release: ReleaseInfo, apkFile: File) {
        val appContext = context.applicationContext
        if (!apkFile.isFile) {
            downloadAndInstall(context, release)
            return
        }
        if (!ApkInstaller.canInstallPackages(appContext)) {
            _state.value = UpdateUiState.PermissionRequired(release, apkFile)
            return
        }
        ApkInstaller.launchSystemInstaller(appContext, apkFile).fold(
            onSuccess = {
                _state.value = UpdateUiState.ReadyToInstall(release, apkFile, sha256Verified = true)
            },
            onFailure = { e ->
                _state.value = UpdateUiState.Error(
                    message = "インストーラの起動に失敗しました: ${e.message ?: e.javaClass.simpleName}",
                )
            },
        )
    }

    fun reset() {
        _state.value = UpdateUiState.Idle
    }

    private suspend fun verifySha256(
        release: ReleaseInfo,
        apkName: String,
        apkFile: File,
        token: String?,
    ): Result<Boolean> {
        val shaAsset = release.sha256Asset
        if (shaAsset == null) {
            return if (config.requireSha256Verification) {
                Result.failure(IllegalStateException("SHA256SUMS.txt が添付されていないためインストールを中止しました"))
            } else {
                Result.success(false)
            }
        }
        val shaText = GitHubReleaseClient.fetchTextAsset(shaAsset, token).getOrElse { e ->
            return Result.failure(IllegalStateException("SHA256SUMS.txt の取得に失敗しました: ${e.message}"))
        }
        val sums = Sha256Verifier.parseSha256Sums(shaText)
        val expected = sums[apkName] ?: sums.values.singleOrNull()
            ?: return Result.failure(IllegalStateException("SHA256SUMS.txt に ${apkName} のハッシュが見つかりません"))

        return if (Sha256Verifier.verify(apkFile, expected)) {
            Result.success(true)
        } else {
            Result.failure(IllegalStateException("APK の SHA-256 ハッシュが一致しません（破損または改ざんの可能性があります）"))
        }
    }

    internal fun isReleaseNewer(release: ReleaseInfo): Boolean {
        val current = SemanticVersion.parse(config.currentVersionName)
        if (current != null) {
            return release.version.isNewerThan(current)
        }
        return config.currentVersionCode > 0 && release.version.toVersionCode() > config.currentVersionCode
    }
}
