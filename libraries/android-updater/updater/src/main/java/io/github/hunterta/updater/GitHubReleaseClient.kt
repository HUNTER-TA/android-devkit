package io.github.hunterta.updater

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL

class GitHubReleaseException(
    val statusCode: Int,
    override val message: String,
) : IOException(message)

/**
 * Zero-dependency GitHub Releases API client supporting both Public and Private repositories.
 */
object GitHubReleaseClient {

    private const val API_BASE = "https://api.github.com"
    private const val USER_AGENT = "HUNTER-TA-AndroidUpdater/1.0"
    private const val CONNECT_TIMEOUT_MS = 15_000
    private const val READ_TIMEOUT_MS = 30_000
    private const val MAX_REDIRECTS = 5

    suspend fun fetchLatestRelease(config: UpdateConfig): Result<ReleaseInfo> = withContext(Dispatchers.IO) {
        runCatching {
            val token = config.authTokenProvider()?.trim()?.takeIf { it.isNotEmpty() }
            if (config.isPrivateRepo && token == null) {
                throw GitHubReleaseException(
                    statusCode = 401,
                    message = "プライベートリポジトリの更新確認には GitHub トークン（Contents: Read）の設定が必要です",
                )
            }

            val endpoint = if (config.includePrereleases) {
                "$API_BASE/repos/${config.owner}/${config.repo}/releases?per_page=10"
            } else {
                "$API_BASE/repos/${config.owner}/${config.repo}/releases/latest"
            }

            val responseText = requestText(
                urlString = endpoint,
                acceptHeader = "application/vnd.github+json",
                token = token,
            )

            val parsed = if (config.includePrereleases) {
                GitHubReleaseParser.parseReleaseList(
                    jsonText = responseText,
                    apkAssetPrefix = config.apkAssetPrefix,
                    includePrereleases = true,
                )
            } else {
                GitHubReleaseParser.parseSingleRelease(
                    jsonText = responseText,
                    apkAssetPrefix = config.apkAssetPrefix,
                )
            }

            parsed ?: throw GitHubReleaseException(
                statusCode = 404,
                message = "有効なリリースバージョンが見つかりませんでした",
            )
        }
    }

    suspend fun fetchTextAsset(asset: ReleaseAsset, token: String?): Result<String> = withContext(Dispatchers.IO) {
        runCatching {
            val useApi = !token.isNullOrBlank() && asset.apiUrl.isNotBlank()
            requestText(
                urlString = if (useApi) asset.apiUrl else asset.browserDownloadUrl,
                acceptHeader = if (useApi) "application/octet-stream" else "*/*",
                token = token,
            )
        }
    }

    suspend fun downloadAsset(
        asset: ReleaseAsset,
        targetFile: File,
        token: String?,
        onProgress: (downloadedBytes: Long, totalBytes: Long) -> Unit,
    ): Result<File> = withContext(Dispatchers.IO) {
        runCatching {
            val useApi = !token.isNullOrBlank() && asset.apiUrl.isNotBlank()
            val startUrl = if (useApi) asset.apiUrl else asset.browserDownloadUrl
            val accept = if (useApi) "application/octet-stream" else "*/*"

            val conn = openWithRedirects(startUrl, accept, token)
            try {
                val totalBytes = conn.contentLengthLong.takeIf { it > 0L } ?: asset.size
                targetFile.parentFile?.mkdirs()
                val tmpFile = File(targetFile.parentFile, "${targetFile.name}.part")
                if (tmpFile.exists()) tmpFile.delete()

                var downloaded = 0L
                val buffer = ByteArray(16 * 1024)
                conn.inputStream.use { input ->
                    tmpFile.outputStream().use { output ->
                        while (true) {
                            currentCoroutineContext().ensureActive()
                            val read = input.read(buffer)
                            if (read <= 0) break
                            output.write(buffer, 0, read)
                            downloaded += read
                            onProgress(downloaded, totalBytes)
                        }
                        output.flush()
                    }
                }
                if (targetFile.exists()) targetFile.delete()
                if (!tmpFile.renameTo(targetFile)) {
                    tmpFile.copyTo(targetFile, overwrite = true)
                    tmpFile.delete()
                }
                targetFile
            } finally {
                conn.disconnect()
            }
        }
    }

    private fun requestText(
        urlString: String,
        acceptHeader: String,
        token: String?,
    ): String {
        val conn = openWithRedirects(urlString, acceptHeader, token)
        return try {
            conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
        } finally {
            conn.disconnect()
        }
    }

    private fun openWithRedirects(
        startUrl: String,
        acceptHeader: String,
        token: String?,
    ): HttpURLConnection {
        var currentUrl = URL(startUrl)
        val initialHost = currentUrl.host.lowercase()
        var currentAccept = acceptHeader

        for (redirectCount in 0..MAX_REDIRECTS) {
            val conn = (currentUrl.openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                setRequestProperty("User-Agent", USER_AGENT)
                setRequestProperty("Accept", currentAccept)
                setRequestProperty("X-GitHub-Api-Version", "2022-11-28")
                // Only send Authorization header to the initial API host; strip on cross-host redirects (e.g. S3)
                if (!token.isNullOrBlank() && currentUrl.host.equals(initialHost, ignoreCase = true)) {
                    setRequestProperty("Authorization", "Bearer $token")
                }
            }

            val code = conn.responseCode
            if (code in 301..303 || code == 307 || code == 308) {
                val location = conn.getHeaderField("Location")
                conn.disconnect()
                if (location.isNullOrBlank()) {
                    throw GitHubReleaseException(code, "リダイレクト先 URL が空です (HTTP $code)")
                }
                currentUrl = URL(currentUrl, location)
                currentAccept = "*/*"
                continue
            }

            if (code !in 200..299) {
                val errorBody = runCatching {
                    conn.errorStream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }
                }.getOrNull().orEmpty()
                conn.disconnect()
                throw GitHubReleaseException(code, formatHttpError(code, errorBody))
            }

            return conn
        }

        throw GitHubReleaseException(310, "リダイレクト回数が上限を超えました")
    }

    private fun formatHttpError(code: Int, body: String): String = when (code) {
        401 -> "GitHub 認証に失敗しました (HTTP 401)。トークンを確認してください"
        403 -> if (body.contains("rate limit", ignoreCase = true)) {
            "GitHub API のレート制限に達しました。しばらく待ってから再試行してください"
        } else {
            "アクセスが拒否されました (HTTP 403)。トークン権限（Contents: Read）を確認してください"
        }
        404 -> "リリースが見つかりません (HTTP 404)。未公開またはプライベートリポジトリの可能性があります"
        else -> "GitHub API エラー (HTTP $code)"
    }
}
