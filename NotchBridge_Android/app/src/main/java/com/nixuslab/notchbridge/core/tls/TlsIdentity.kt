package com.nixuslab.notchbridge.core.tls

import com.nixuslab.notchbridge.core.protocol.NbJson
import com.nixuslab.notchbridge.core.util.Hashing
import kotlinx.serialization.Serializable
import org.bouncycastle.asn1.x500.X500NameBuilder
import org.bouncycastle.asn1.x500.style.BCStyle
import org.bouncycastle.asn1.x509.BasicConstraints
import org.bouncycastle.asn1.x509.ExtendedKeyUsage
import org.bouncycastle.asn1.x509.Extension
import org.bouncycastle.asn1.x509.KeyPurposeId
import org.bouncycastle.asn1.x509.KeyUsage
import org.bouncycastle.cert.jcajce.JcaX509v3CertificateBuilder
import org.bouncycastle.operator.jcajce.JcaContentSignerBuilder
import java.io.ByteArrayInputStream
import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.spec.PKCS8EncodedKeySpec
import java.time.Instant
import java.time.ZoneOffset
import java.time.temporal.ChronoUnit
import java.util.Base64
import java.util.Date

/** 이 기기의 TLS 신원(자체 서명 인증서 + 개인 키). 서버·클라이언트 양쪽에 같은 인증서를 쓴다. */
interface TlsIdentity {
    val certificate: X509Certificate
    val privateKey: PrivateKey
    val fingerprint: String get() = Hashing.fingerprint(certificate)
}

class SoftwareIdentity(
    override val certificate: X509Certificate,
    override val privateKey: PrivateKey,
) : TlsIdentity {
    override val fingerprint: String = Hashing.fingerprint(certificate)
}

/**
 * §2: RSA-2048, SHA256withRSA, 주체 CN `NotchBridge <기기 이름>`, 유효기간 생성 시각 −1일 ~ +10년.
 * BouncyCastle은 인증서 구조를 만드는 데만 쓰고 JCA provider로 등록하지 않는다(Android 내장 "BC"와 충돌 방지).
 * 키 생성·서명은 플랫폼 provider를 쓴다.
 */
object IdentityGenerator {
    fun generate(
        commonName: String,
        now: Instant = Instant.now(),
        random: SecureRandom = SecureRandom(),
    ): SoftwareIdentity {
        val kpg = KeyPairGenerator.getInstance("RSA")
        kpg.initialize(2048, random)
        val keyPair = kpg.generateKeyPair()

        val name = X500NameBuilder(BCStyle.INSTANCE).addRDN(BCStyle.CN, commonName).build()
        // 양수, 최대 16바이트 serial(webpki 등 엄격한 파서가 받아들이는 범위).
        val serial = BigInteger(126, random).add(BigInteger.ONE)
        val notBefore = Date.from(now.minus(1, ChronoUnit.DAYS))
        val notAfter = Date.from(now.atOffset(ZoneOffset.UTC).plusYears(10).toInstant())

        val builder = JcaX509v3CertificateBuilder(name, serial, notBefore, notAfter, name, keyPair.public)
        // 일반적인 leaf 인증서 형태(CA:true를 쓰면 일부 검증기가 end-entity로 거부한다).
        builder.addExtension(Extension.basicConstraints, true, BasicConstraints(false))
        builder.addExtension(
            Extension.keyUsage,
            true,
            KeyUsage(KeyUsage.digitalSignature or KeyUsage.keyEncipherment),
        )
        builder.addExtension(
            Extension.extendedKeyUsage,
            false,
            ExtendedKeyUsage(arrayOf(KeyPurposeId.id_kp_serverAuth, KeyPurposeId.id_kp_clientAuth)),
        )
        val signer = JcaContentSignerBuilder("SHA256withRSA").setSecureRandom(random).build(keyPair.private)
        val holder = builder.build(signer)
        val cert = CertificateFactory.getInstance("X.509")
            .generateCertificate(ByteArrayInputStream(holder.encoded)) as X509Certificate
        return SoftwareIdentity(cert, keyPair.private)
    }
}

/** 신원을 바이트로 직렬화한다. 저장 시 반드시 바깥에서 암호화한다(Android: Keystore AES-GCM). */
object IdentityCodec {
    @Serializable
    private data class Payload(val v: Int, val certDer: String, val keyPkcs8: String)

    fun encode(identity: TlsIdentity): ByteArray {
        val b64 = Base64.getEncoder()
        val payload = Payload(1, b64.encodeToString(identity.certificate.encoded), b64.encodeToString(identity.privateKey.encoded))
        return NbJson.encodeToString(Payload.serializer(), payload).toByteArray(Charsets.UTF_8)
    }

    fun decode(bytes: ByteArray): SoftwareIdentity {
        val payload = NbJson.decodeFromString(Payload.serializer(), bytes.toString(Charsets.UTF_8))
        require(payload.v == 1) { "unsupported identity payload version ${payload.v}" }
        val b64 = Base64.getDecoder()
        val cert = CertificateFactory.getInstance("X.509")
            .generateCertificate(ByteArrayInputStream(b64.decode(payload.certDer))) as X509Certificate
        val key = KeyFactory.getInstance("RSA").generatePrivate(PKCS8EncodedKeySpec(b64.decode(payload.keyPkcs8)))
        return SoftwareIdentity(cert, key)
    }
}
