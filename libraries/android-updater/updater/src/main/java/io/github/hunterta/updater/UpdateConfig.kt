package io.github.hunterta.updater

import android.content.Context
import java.io.File

/**
 * Configuration for GitHub Releases based in-app updates.
 */
data class UpdateConfig(
    val owner: String = "HUNTER-TA",
    val repo: String,
    val currentVersionName: String,
    val currentVersionCode: Int = 0,
    val apkAssetPrefix: String = repo,
    val includePrereleases: Boolean = false,
    val isPrivateRepo: Boolean = false,
    val authTokenProvider: () -> String? = { null },
    val requireSha256Verification: Boolean = true,
    val customApkInstaller: (suspend (Context, File) -> Result<Unit>)? = null,
) {
    val releasesWebUrl: String
        get() = "https://github.com/$owner/$repo/releases"
}
