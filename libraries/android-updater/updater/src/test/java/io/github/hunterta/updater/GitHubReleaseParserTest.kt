package io.github.hunterta.updater

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class GitHubReleaseParserTest {

    @Test
    fun selectsReleaseApkOverDebugAndFindsSha256Asset() {
        val json = """
            {
              "tag_name": "v1.2.0",
              "name": "PowerTether v1.2.0",
              "body": "### Changes\n- Added in-app updater",
              "html_url": "https://github.com/HUNTER-TA/power-tether/releases/tag/v1.2.0",
              "prerelease": false,
              "published_at": "2026-12-26T00:00:00Z",
              "assets": [
                {
                  "name": "power-tether-v1.2.0-debug.apk",
                  "size": 1000,
                  "browser_download_url": "https://example.com/debug.apk",
                  "url": "https://api.github.com/repos/HUNTER-TA/power-tether/releases/assets/1"
                },
                {
                  "name": "power-tether-v1.2.0-release.apk",
                  "size": 2000,
                  "browser_download_url": "https://example.com/release.apk",
                  "url": "https://api.github.com/repos/HUNTER-TA/power-tether/releases/assets/2"
                },
                {
                  "name": "SHA256SUMS.txt",
                  "size": 120,
                  "browser_download_url": "https://example.com/SHA256SUMS.txt",
                  "url": "https://api.github.com/repos/HUNTER-TA/power-tether/releases/assets/3"
                }
              ]
            }
        """.trimIndent()

        val release = GitHubReleaseParser.parseSingleRelease(json, "power-tether")
        assertNotNull(release)
        assertEquals("v1.2.0", release!!.tagName)
        assertEquals("power-tether-v1.2.0-release.apk", release.apkAsset?.name)
        assertEquals("SHA256SUMS.txt", release.sha256Asset?.name)
    }

    @Test
    fun filtersPrereleasesWhenDisabledInList() {
        val json = """
            [
              {
                "tag_name": "v2.0.0-beta.1",
                "name": "Beta",
                "draft": false,
                "prerelease": true,
                "assets": []
              },
              {
                "tag_name": "v1.5.0",
                "name": "Stable",
                "draft": false,
                "prerelease": false,
                "assets": []
              },
              {
                "tag_name": "v3.0.0",
                "name": "Draft",
                "draft": true,
                "prerelease": false,
                "assets": []
              }
            ]
        """.trimIndent()

        val stableOnly = GitHubReleaseParser.parseReleaseList(json, "app", includePrereleases = false)
        assertEquals("v1.5.0", stableOnly?.tagName)

        val withPre = GitHubReleaseParser.parseReleaseList(json, "app", includePrereleases = true)
        assertEquals("v2.0.0-beta.1", withPre?.tagName)

        val empty = GitHubReleaseParser.parseReleaseList("[]", "app", includePrereleases = true)
        assertNull(empty)
    }
}
