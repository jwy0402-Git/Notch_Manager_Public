package com.nixuslab.notchbridge.core

import com.nixuslab.notchbridge.core.discovery.DiscoveryRules
import com.nixuslab.notchbridge.core.protocol.MulticastDto
import com.nixuslab.notchbridge.core.tls.IdentityCodec
import com.nixuslab.notchbridge.core.tls.IdentityGenerator
import com.nixuslab.notchbridge.core.util.FileNameSanitizer
import com.nixuslab.notchbridge.core.util.Hashing
import java.io.ByteArrayInputStream
import java.security.interfaces.RSAPublicKey
import java.time.Duration
import java.time.Instant
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class FileNameSanitizerTest {
    private fun s(x: String?) = FileNameSanitizer.sanitize(x)

    @Test fun pathTraversalRemoved() = assertEquals("a", s("../a"))
    @Test fun nestedTraversalRemoved() = assertEquals("etcpasswd", s("../../etc/passwd"))
    @Test fun separatorsRemoved() = assertEquals("ab", s("a/b"))
    @Test fun backslashRemoved() = assertEquals("ab.txt", s("a\\b.txt"))
    @Test fun controlCharsRemoved() = assertEquals("abc.txt", s("a\u0000b\u001Fc\u007F.txt"))
    @Test fun newlineRemoved() = assertEquals("evilname.jpg", s("evil\nname.jpg"))
    @Test fun emptyBecomesFile() = assertEquals("file", s(""))
    @Test fun nullBecomesFile() = assertEquals("file", s(null))
    @Test fun onlyDotsBecomesFile() = assertEquals("file", s("..."))
    @Test fun onlySeparatorsBecomesFile() = assertEquals("file", s("../.."))
    @Test fun whitespaceBecomesFile() = assertEquals("file", s("   "))
    @Test fun normalNameKept() = assertEquals("사진 2026.jpg", s("사진 2026.jpg"))
    @Test fun dotfileKept() = assertEquals(".bashrc", s(".bashrc"))

    @Test
    fun overlongTruncatedTo255BytesKeepingExtension() {
        val name = "가".repeat(200) + ".jpg" // 600 + 4 bytes
        val out = s(name)
        assertTrue(out.toByteArray(Charsets.UTF_8).size <= 255)
        assertTrue(out.endsWith(".jpg"))
        assertTrue(out.startsWith("가"))
        // 코드 포인트가 쪼개지지 않았는지(디코딩 왕복이 같아야 함)
        assertEquals(out, String(out.toByteArray(Charsets.UTF_8), Charsets.UTF_8))
    }

    @Test
    fun overlongAsciiWithoutExtension() {
        val out = s("x".repeat(1000))
        assertEquals(255, out.toByteArray(Charsets.UTF_8).size)
    }

    @Test
    fun emojiNotSplit() {
        val out = FileNameSanitizer.truncateUtf8("😀😀", 5)
        assertEquals("😀", out)
    }
}

class HashingTest {
    @Test
    fun sha256OfKnownVectors() {
        assertEquals("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", Hashing.sha256Hex(ByteArray(0)))
        assertEquals("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", Hashing.sha256Hex("abc".toByteArray()))
    }

    @Test
    fun streamHashMatchesBytesAndCountsSize() {
        val data = ByteArray(300_000) { (it * 31).toByte() }
        val r = Hashing.sha256Hex(ByteArrayInputStream(data))
        assertEquals(Hashing.sha256Hex(data), r.sha256)
        assertEquals(300_000L, r.size)
    }

    @Test
    fun fingerprintIsUppercase64HexOfDer() {
        val id = IdentityGenerator.generate("NotchBridge Test")
        val fp = id.fingerprint
        assertEquals(64, fp.length)
        assertEquals(fp.uppercase(), fp)
        assertEquals(Hashing.sha256Hex(id.certificate.encoded).uppercase(), fp)
        assertTrue(Hashing.fingerprintEquals(fp, fp.lowercase()))
        assertEquals(fp.take(8), Hashing.shortCode(fp))
    }

    @Test
    fun sha256HexValidation() {
        assertTrue(Hashing.isSha256Hex("A".repeat(64)))
        assertFalse(Hashing.isSha256Hex("g".repeat(64)))
        assertFalse(Hashing.isSha256Hex("a".repeat(63)))
    }
}

class IdentityTest {
    @Test
    fun certificateMatchesContract() {
        val now = Instant.parse("2026-10-31T00:00:00Z")
        val id = IdentityGenerator.generate("NotchBridge Galaxy S25 Ultra", now)
        val cert = id.certificate
        assertEquals(3, cert.version)
        assertEquals("SHA256withRSA", cert.sigAlgName.replace("WITH", "with"))
        assertEquals(2048, (cert.publicKey as RSAPublicKey).modulus.bitLength())
        assertTrue(cert.subjectX500Principal.name.contains("CN=NotchBridge Galaxy S25 Ultra"))
        assertEquals(cert.subjectX500Principal, cert.issuerX500Principal)
        assertEquals(now.minus(Duration.ofDays(1)), cert.notBefore.toInstant())
        assertEquals(Instant.parse("2036-10-31T00:00:00Z"), cert.notAfter.toInstant())
        assertEquals(-1, cert.basicConstraints) // CA 아님
        assertTrue(cert.serialNumber.signum() > 0)
        cert.verify(cert.publicKey) // 자체 서명 검증
    }

    @Test
    fun codecRoundTripKeepsFingerprintAndKey() {
        val id = IdentityGenerator.generate("NotchBridge Test")
        val back = IdentityCodec.decode(IdentityCodec.encode(id))
        assertEquals(id.fingerprint, back.fingerprint)
        assertArrayEquals(id.privateKey.encoded, back.privateKey.encoded)
    }
}

class DiscoveryRulesTest {
    @Test
    fun selfIsIgnoredByFingerprintCaseInsensitive() {
        val fp = "AB".repeat(32)
        val mine = MulticastDto(alias = "me", fingerprint = fp.lowercase())
        val other = MulticastDto(alias = "other", fingerprint = "CD".repeat(32))
        assertTrue(DiscoveryRules.shouldIgnore(mine, fp))
        assertFalse(DiscoveryRules.shouldIgnore(other, fp))
    }

    @Test
    fun parseIgnoresGarbage() {
        val bad = "not json".toByteArray()
        assertEquals(null, DiscoveryRules.parse(bad, bad.size))
    }
}
