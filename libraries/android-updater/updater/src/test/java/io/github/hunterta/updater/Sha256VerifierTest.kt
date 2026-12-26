package io.github.hunterta.updater

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

class Sha256VerifierTest {

    @get:Rule
    val tempFolder = TemporaryFolder()

    @Test
    fun parseSha256SumsHandlesMultipleFormats() {
        val hashA = "a".repeat(64)
        val hashB = "B".repeat(64)
        val text = """
            # comment line
            $hashA  power-tether-v1.0.0-release.apk
            $hashB *dist/auto-hotspot-v0.4.0-release.apk
            invalid line
        """.trimIndent()

        val parsed = Sha256Verifier.parseSha256Sums(text)
        assertEquals(2, parsed.size)
        assertEquals(hashA, parsed["power-tether-v1.0.0-release.apk"])
        assertEquals("b".repeat(64), parsed["auto-hotspot-v0.4.0-release.apk"])
    }

    @Test
    fun verifyDetectsMatchAndTampering() {
        val file = tempFolder.newFile("sample.apk")
        file.writeBytes("android-updater-payload".toByteArray())

        val expected = Sha256Verifier.computeSha256(file)
        assertTrue(Sha256Verifier.verify(file, expected))
        assertTrue(Sha256Verifier.verify(file, expected.uppercase()))
        assertFalse(Sha256Verifier.verify(file, "0".repeat(64)))
        assertFalse(Sha256Verifier.verify(file, "not-a-valid-hash"))
    }
}
