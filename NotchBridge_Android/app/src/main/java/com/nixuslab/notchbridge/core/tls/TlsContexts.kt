package com.nixuslab.notchbridge.core.tls

import com.nixuslab.notchbridge.core.util.Hashing
import java.net.Socket
import java.security.Principal
import java.security.PrivateKey
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.Date
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509ExtendedTrustManager

/** 단일 신원을 내놓는 KeyManager. 서버·클라이언트 모두 같은 인증서를 제시한다. */
class SingleIdentityKeyManager(private val identity: TlsIdentity) : X509ExtendedKeyManager() {
    private val alias = "notchbridge"
    private val algorithm: String = identity.privateKey.algorithm

    private fun matches(keyType: String?): Boolean = keyType == null || keyType.equals(algorithm, ignoreCase = true)

    override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? =
        if (matches(keyType)) arrayOf(alias) else null

    override fun chooseClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, socket: Socket?): String? =
        if (keyType == null || keyType.any { matches(it) }) alias else null

    override fun chooseEngineClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, engine: SSLEngine?): String? =
        chooseClientAlias(keyType, issuers, null)

    override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?): Array<String>? =
        if (matches(keyType)) arrayOf(alias) else null

    override fun chooseServerAlias(keyType: String?, issuers: Array<out Principal>?, socket: Socket?): String? =
        if (matches(keyType)) alias else null

    override fun chooseEngineServerAlias(keyType: String?, issuers: Array<out Principal>?, engine: SSLEngine?): String? =
        chooseServerAlias(keyType, issuers, null)

    override fun getCertificateChain(alias: String?): Array<X509Certificate> = arrayOf(identity.certificate)

    override fun getPrivateKey(alias: String?): PrivateKey = identity.privateKey
}

/**
 * 서버용 TrustManager(§2): TLS 단계에서는 자체 서명 클라이언트 인증서를 받아들인다.
 * 인증서 자신의 유효기간과(자체 발급이면) 자체 서명만 확인한다. 신뢰 여부는 애플리케이션 단계에서 지문으로 판단한다.
 * `getAcceptedIssuers()`는 빈 배열이어야 CertificateRequest에 CA 목록이 실리지 않아 어떤 클라이언트든 인증서를 낸다.
 */
class AnyClientCertTrustManager(private val clock: () -> Long = System::currentTimeMillis) : X509ExtendedTrustManager() {
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = validate(chain)
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = validate(chain)
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = validate(chain)

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) =
        throw CertificateException("server-side trust manager")
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) =
        throw CertificateException("server-side trust manager")
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) =
        throw CertificateException("server-side trust manager")

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()

    private fun validate(chain: Array<out X509Certificate>?) {
        if (chain.isNullOrEmpty()) throw CertificateException("client certificate required")
        CertificateChecks.validateSelfContained(chain, Date(clock()))
    }
}

object CertificateChecks {
    /** 각 인증서의 유효기간, 체인 연결 서명, 마지막이 자체 발급이면 자체 서명을 확인한다. */
    fun validateSelfContained(chain: Array<out X509Certificate>, now: Date) {
        try {
            for (i in chain.indices) {
                val cert = chain[i]
                cert.checkValidity(now)
                if (i + 1 < chain.size) {
                    cert.verify(chain[i + 1].publicKey)
                } else if (cert.subjectX500Principal == cert.issuerX500Principal) {
                    cert.verify(cert.publicKey)
                }
            }
        } catch (e: CertificateException) {
            throw e
        } catch (e: Exception) {
            throw CertificateException("certificate verification failed: ${e.javaClass.simpleName}", e)
        }
    }
}

/**
 * 클라이언트용 TrustManager(§2): 서버 인증서를 알려진 지문으로 고정한다.
 * `expectedFingerprint`가 null이면 탐색(직접 입력 register) 단계라 고정하지 않고 관측한 지문만 기록한다.
 */
class PinningTrustManager(private val expectedFingerprint: String?) : X509ExtendedTrustManager() {
    @Volatile
    var observedFingerprint: String? = null
        private set

    @Volatile
    var pinMismatch: Boolean = false
        private set

    private fun check(chain: Array<out X509Certificate>?) {
        if (chain.isNullOrEmpty()) throw CertificateException("server certificate missing")
        val fp = Hashing.fingerprint(chain[0])
        observedFingerprint = fp
        if (expectedFingerprint != null && !fp.equals(expectedFingerprint, ignoreCase = true)) {
            pinMismatch = true
            throw CertificateException("server certificate fingerprint mismatch")
        }
    }

    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = check(chain)
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = check(chain)
    override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = check(chain)

    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) =
        throw CertificateException("client-side trust manager")
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) =
        throw CertificateException("client-side trust manager")
    override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) =
        throw CertificateException("client-side trust manager")

    override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
}

object TlsContexts {
    private val PREFERRED_PROTOCOLS = listOf("TLSv1.3", "TLSv1.2")

    fun serverContext(identity: TlsIdentity, clock: () -> Long = System::currentTimeMillis): SSLContext =
        SSLContext.getInstance("TLS").apply {
            init(arrayOf(SingleIdentityKeyManager(identity)), arrayOf(AnyClientCertTrustManager(clock)), SecureRandom())
        }

    fun clientContext(identity: TlsIdentity, trustManager: PinningTrustManager): SSLContext =
        SSLContext.getInstance("TLS").apply {
            init(arrayOf(SingleIdentityKeyManager(identity)), arrayOf(trustManager), SecureRandom())
        }

    /** TLS 1.2 이상만 켠다. */
    fun restrictProtocols(supported: Array<String>): Array<String> {
        val filtered = PREFERRED_PROTOCOLS.filter { it in supported }
        return if (filtered.isEmpty()) supported else filtered.toTypedArray()
    }

    fun peerFingerprint(socket: SSLSocket): String? {
        val certs = try {
            socket.session.peerCertificates
        } catch (_: Exception) {
            return null
        }
        val leaf = certs.firstOrNull() as? X509Certificate ?: return null
        return Hashing.fingerprint(leaf)
    }
}
