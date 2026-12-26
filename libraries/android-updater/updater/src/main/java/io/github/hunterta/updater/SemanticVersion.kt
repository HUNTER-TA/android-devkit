package io.github.hunterta.updater

/**
 * Semantic version parser & comparator supporting tags like "v1.2.3", "1.2.3", and "v1.2.3-rc.1".
 */
data class SemanticVersion(
    val major: Int,
    val minor: Int,
    val patch: Int,
    val preRelease: String? = null,
) : Comparable<SemanticVersion> {

    fun toVersionCode(): Int = major * 10000 + minor * 100 + patch

    fun isNewerThan(other: SemanticVersion): Boolean = compareTo(other) > 0

    override fun compareTo(other: SemanticVersion): Int {
        if (major != other.major) return major.compareTo(other.major)
        if (minor != other.minor) return minor.compareTo(other.minor)
        if (patch != other.patch) return patch.compareTo(other.patch)

        // Release version > pre-release version with identical major.minor.patch
        val a = preRelease
        val b = other.preRelease
        if (a == null && b == null) return 0
        if (a == null) return 1
        if (b == null) return -1

        val aParts = a.split(".")
        val bParts = b.split(".")
        val count = maxOf(aParts.size, bParts.size)
        for (i in 0 until count) {
            if (i >= aParts.size) return -1
            if (i >= bParts.size) return 1
            val aPart = aParts[i]
            val bPart = bParts[i]
            val aNum = aPart.toIntOrNull()
            val bNum = bPart.toIntOrNull()
            val cmp = when {
                aNum != null && bNum != null -> aNum.compareTo(bNum)
                aNum != null -> -1
                bNum != null -> 1
                else -> aPart.compareTo(bPart)
            }
            if (cmp != 0) return cmp
        }
        return 0
    }

    override fun toString(): String = buildString {
        append("$major.$minor.$patch")
        if (!preRelease.isNullOrBlank()) {
            append("-$preRelease")
        }
    }

    companion object {
        private val REGEX = Regex("""^v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$""")

        fun parse(raw: String?): SemanticVersion? {
            val trimmed = raw?.trim().orEmpty()
            val match = REGEX.matchEntire(trimmed) ?: return null
            val major = match.groupValues[1].toIntOrNull() ?: return null
            val minor = match.groupValues[2].toIntOrNull() ?: return null
            val patch = match.groupValues[3].toIntOrNull() ?: return null
            val pre = match.groupValues[4].takeIf { it.isNotBlank() }
            return SemanticVersion(major, minor, patch, pre)
        }
    }
}
