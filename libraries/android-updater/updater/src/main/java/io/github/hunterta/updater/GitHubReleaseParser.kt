package io.github.hunterta.updater

import org.json.JSONArray
import org.json.JSONObject

data class ReleaseAsset(
    val name: String,
    val size: Long,
    val browserDownloadUrl: String,
    val apiUrl: String,
)

data class ReleaseInfo(
    val tagName: String,
    val version: SemanticVersion,
    val title: String,
    val body: String,
    val htmlUrl: String,
    val isPrerelease: Boolean,
    val publishedAt: String,
    val apkAsset: ReleaseAsset?,
    val sha256Asset: ReleaseAsset?,
)

object GitHubReleaseParser {

    fun parseSingleRelease(jsonText: String, apkAssetPrefix: String?): ReleaseInfo? {
        val obj = JSONObject(jsonText)
        return parseReleaseObject(obj, apkAssetPrefix)
    }

    fun parseReleaseList(
        jsonText: String,
        apkAssetPrefix: String?,
        includePrereleases: Boolean,
    ): ReleaseInfo? {
        val array = JSONArray(jsonText)
        val candidates = mutableListOf<ReleaseInfo>()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            if (obj.optBoolean("draft", false)) continue
            val isPre = obj.optBoolean("prerelease", false)
            if (isPre && !includePrereleases) continue
            val parsed = parseReleaseObject(obj, apkAssetPrefix) ?: continue
            candidates += parsed
        }
        return candidates.maxWithOrNull(compareBy { it.version })
    }

    private fun parseReleaseObject(obj: JSONObject, apkAssetPrefix: String?): ReleaseInfo? {
        val tagName = obj.optString("tag_name", "").trim()
        val version = SemanticVersion.parse(tagName) ?: return null
        val title = obj.optString("name", "").trim().ifEmpty { tagName }
        val body = obj.optString("body", "").trim()
        val htmlUrl = obj.optString("html_url", "").trim()
        val isPrerelease = obj.optBoolean("prerelease", false)
        val publishedAt = obj.optString("published_at", "").trim()

        val assetsJson = obj.optJSONArray("assets") ?: JSONArray()
        val assets = mutableListOf<ReleaseAsset>()
        for (i in 0 until assetsJson.length()) {
            val a = assetsJson.optJSONObject(i) ?: continue
            val name = a.optString("name", "").trim()
            val browserUrl = a.optString("browser_download_url", "").trim()
            val apiUrl = a.optString("url", "").trim()
            if (name.isEmpty() || (browserUrl.isEmpty() && apiUrl.isEmpty())) continue
            assets += ReleaseAsset(
                name = name,
                size = a.optLong("size", -1L),
                browserDownloadUrl = browserUrl,
                apiUrl = apiUrl,
            )
        }

        val apkAsset = selectApkAsset(assets, apkAssetPrefix)
        val sha256Asset = assets.firstOrNull {
            it.name.equals("SHA256SUMS.txt", ignoreCase = true) ||
                it.name.endsWith(".sha256", ignoreCase = true)
        }

        return ReleaseInfo(
            tagName = tagName,
            version = version,
            title = title,
            body = body,
            htmlUrl = htmlUrl,
            isPrerelease = isPrerelease,
            publishedAt = publishedAt,
            apkAsset = apkAsset,
            sha256Asset = sha256Asset,
        )
    }

    internal fun selectApkAsset(assets: List<ReleaseAsset>, prefix: String?): ReleaseAsset? {
        val apks = assets.filter { it.name.endsWith(".apk", ignoreCase = true) }
        if (apks.isEmpty()) return null
        val cleanPrefix = prefix?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }

        if (cleanPrefix != null) {
            apks.firstOrNull {
                val lower = it.name.lowercase()
                lower.startsWith("$cleanPrefix-") && lower.contains("-release")
            }?.let { return it }
        }
        apks.firstOrNull { it.name.lowercase().contains("-release") }?.let { return it }
        if (cleanPrefix != null) {
            apks.firstOrNull { it.name.lowercase().startsWith("$cleanPrefix-") }?.let { return it }
        }
        return apks.first()
    }
}
