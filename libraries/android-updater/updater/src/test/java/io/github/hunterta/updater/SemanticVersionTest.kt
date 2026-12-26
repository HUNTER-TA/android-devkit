package io.github.hunterta.updater

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SemanticVersionTest {

    @Test
    fun parseStandardAndPrefixedVersions() {
        val v1 = SemanticVersion.parse("v1.2.3")!!
        assertEquals(1, v1.major)
        assertEquals(2, v1.minor)
        assertEquals(3, v1.patch)
        assertNull(v1.preRelease)
        assertEquals(10203, v1.toVersionCode())

        val v2 = SemanticVersion.parse("0.9.1-rc.2")!!
        assertEquals(0, v2.major)
        assertEquals(9, v2.minor)
        assertEquals(1, v2.patch)
        assertEquals("rc.2", v2.preRelease)
    }

    @Test
    fun compareOrderingAndPrereleaseRules() {
        val v090 = SemanticVersion.parse("v0.9.0")!!
        val v091Rc1 = SemanticVersion.parse("v0.9.1-rc.1")!!
        val v091Rc2 = SemanticVersion.parse("v0.9.1-rc.2")!!
        val v091 = SemanticVersion.parse("v0.9.1")!!
        val v100 = SemanticVersion.parse("v1.0.0")!!

        assertTrue(v091Rc1.isNewerThan(v090))
        assertTrue(v091Rc2.isNewerThan(v091Rc1))
        assertTrue(v091.isNewerThan(v091Rc2))
        assertTrue(v100.isNewerThan(v091))
        assertFalse(v091.isNewerThan(v091))
        assertFalse(v090.isNewerThan(v091))
    }

    @Test
    fun rejectInvalidVersions() {
        assertNull(SemanticVersion.parse(""))
        assertNull(SemanticVersion.parse("latest"))
        assertNull(SemanticVersion.parse("v1.2"))
    }
}
