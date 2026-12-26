package io.github.hunterta.updater

import java.io.File
import java.security.MessageDigest
import java.util.Locale

/**
 * Parses SHA256SUMS.txt and verifies downloaded APK files.
 */
object Sha256Verifier {

    private val LINE_REGEX = Regex("""^([0-9a-fA-F]{64})\s+\*?(.+)$""")

    fun parseSha256Sums(content: String): Map<String, String> {
        val result = linkedMapOf<String, String>()
        content.lineSequence()
            .map { it.trim() }
            .filter { it.isNotEmpty() && !it.startsWith("#") }
            .forEach { line ->
                val match = LINE_REGEX.matchEntire(line) ?: return@forEach
                val hash = match.groupValues[1].lowercase(Locale.US)
                val rawName = match.groupValues[2].trim()
                val baseName = rawName.substringAfterLast('/').substringAfterLast('\\')
                if (baseName.isNotEmpty()) {
                    result[baseName] = hash
                }
            }
        return result
    }

    fun computeSha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(8192)
        file.inputStream().use { input ->
            while (true) {
                val read = input.read(buffer)
                if (read <= 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().toHexString()
    }

    fun computeSha256(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256")
        return digest.digest(bytes).toHexString()
    }

    fun verify(file: File, expectedHex: String): Boolean {
        val normalizedExpected = expectedHex.trim().lowercase(Locale.US)
        if (normalizedExpected.length != 64 || !normalizedExpected.all { it in '0'..'9' || it in 'a'..'f' }) {
            return false
        }
        if (!file.isFile) return false
        return computeSha256(file) == normalizedExpected
    }

    private fun ByteArray.toHexString(): String {
        val chars = CharArray(size * 2)
        val hex = "0123456789abcdef"
        for (i in indices) {
            val v = this[i].toInt() and 0xFF
            chars[i * 2] = hex[v ushr 4]
            chars[i * 2 + 1] = hex[v and 0x0F]
        }
        return String(chars)
    }
}
