package com.nixuslab.notchbridge.platform

import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Log
import com.nixuslab.notchbridge.core.NbLog
import com.nixuslab.notchbridge.core.NbLogger
import com.nixuslab.notchbridge.core.tls.IdentityCodec
import com.nixuslab.notchbridge.core.tls.IdentityGenerator
import com.nixuslab.notchbridge.core.tls.TlsIdentity
import java.io.File
import java.net.Inet4Address
import java.net.NetworkInterface
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** core 로그를 logcat으로 보낸다. 태그: NB.Server / NB.Client / NB.Discovery / NB.Receive / NB.Send / NB.App */
object AndroidLogger : NbLogger {
    override fun d(tag: String, msg: String) {
        Log.d(tag, msg)
    }

    override fun i(tag: String, msg: String) {
        Log.i(tag, msg)
    }

    override fun w(tag: String, msg: String, t: Throwable?) {
        Log.w(tag, msg, t)
    }

    override fun e(tag: String, msg: String, t: Throwable?) {
        Log.e(tag, msg, t)
    }
}

data class DeviceInfo(val alias: String, val model: String) {
    companion object {
        fun read(context: Context): DeviceInfo {
            val name = runCatching { Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME) }.getOrNull()
            val fallback = listOf(Build.MANUFACTURER.replaceFirstChar { it.uppercase() }, Build.MODEL).joinToString(" ")
            val alias = name?.trim()?.takeIf { it.isNotEmpty() } ?: fallback
            return DeviceInfo(alias = alias, model = Build.MODEL ?: "Android")
        }
    }
}

/**
 * 이 기기의 TLS 신원을 앱 전용 저장소에 둔다.
 * 인증서 DER + 개인 키 PKCS#8을 Android Keystore의 AES-256-GCM 키로 암호화해 filesDir/identity/identity.bin에 쓴다.
 * Keystore 키를 잃었거나(백업 복원 등) 복호화에 실패하면 새 신원을 만든다(상대 기기에서 다시 신뢰해야 함).
 */
class AndroidIdentityStore(context: Context) {
    private val dir = File(context.filesDir, "identity")
    private val file = File(dir, "identity.bin")

    fun loadOrCreate(deviceAlias: String): TlsIdentity {
        load()?.let { return it }
        NbLog.i(NbLog.TAG_APP, "generating new TLS identity")
        val identity = IdentityGenerator.generate("NotchBridge $deviceAlias")
        save(identity)
        return identity
    }

    private fun load(): TlsIdentity? {
        if (!file.exists()) return null
        return try {
            IdentityCodec.decode(decrypt(file.readBytes()))
        } catch (e: Exception) {
            NbLog.w(NbLog.TAG_APP, "stored identity unreadable (${e.javaClass.simpleName}); regenerating")
            runCatching { file.delete() }
            runCatching { keyStore().deleteEntry(KEY_ALIAS) }
            null
        }
    }

    private fun save(identity: TlsIdentity) {
        dir.mkdirs()
        val tmp = File(dir, "identity.bin.tmp")
        tmp.writeBytes(encrypt(IdentityCodec.encode(identity)))
        Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
    }

    private fun keyStore(): KeyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    private fun secretKey(): SecretKey {
        (keyStore().getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    private fun encrypt(plain: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, secretKey())
        val iv = cipher.iv
        val ct = cipher.doFinal(plain)
        return byteArrayOf(FORMAT_VERSION, iv.size.toByte()) + iv + ct
    }

    private fun decrypt(blob: ByteArray): ByteArray {
        require(blob.size > 2 && blob[0] == FORMAT_VERSION) { "unknown identity format" }
        val ivLen = blob[1].toInt()
        require(ivLen in 12..16 && blob.size > 2 + ivLen) { "corrupt identity file" }
        val iv = blob.copyOfRange(2, 2 + ivLen)
        val key = keyStore().getKey(KEY_ALIAS, null) as? SecretKey ?: error("identity key missing")
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
        return cipher.doFinal(blob, 2 + ivLen, blob.size - 2 - ivLen)
    }

    private companion object {
        const val KEY_ALIAS = "notchbridge_identity_wrap_v1"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val FORMAT_VERSION: Byte = 1
    }
}

object NetworkInfo {
    data class LocalAddress(val interfaceName: String, val address: String)

    /** 사설 IPv4 주소(직접 입력 안내용). Wi-Fi(wlan) 우선. */
    fun localIpv4(): List<LocalAddress> {
        val out = ArrayList<LocalAddress>()
        val ifaces = runCatching { NetworkInterface.getNetworkInterfaces()?.toList() }.getOrNull() ?: return out
        for (nif in ifaces) {
            if (!runCatching { nif.isUp && !nif.isLoopback }.getOrDefault(false)) continue
            for (addr in nif.inetAddresses.toList()) {
                if (addr is Inet4Address && !addr.isLoopbackAddress) out += LocalAddress(nif.name, addr.hostAddress ?: continue)
            }
        }
        return out.sortedBy { rank(it.interfaceName) }
    }

    /** 멀티캐스트를 보낼 인터페이스: 켜져 있고 멀티캐스트를 지원하며 IPv4가 있는 것 중 Wi-Fi 우선. */
    fun preferredMulticastInterface(): NetworkInterface? {
        val ifaces = runCatching { NetworkInterface.getNetworkInterfaces()?.toList() }.getOrNull() ?: return null
        return ifaces.filter { nif ->
            runCatching { nif.isUp && !nif.isLoopback && nif.supportsMulticast() }.getOrDefault(false) &&
                nif.inetAddresses.toList().any { it is Inet4Address }
        }.minByOrNull { rank(it.name) }
    }

    /**
     * 이 주소로 나가는 인터페이스의 경로 종류("local" · "usb" · "vpn" — v0.1.3 B11). 같은 서브넷의 인터페이스를 찾지 못하면 "local".
     * USB 테더링(rndis·usb·ncm) 인터페이스의 서브넷에 있는 상대만 "usb"다.
     */
    fun routeFor(host: String): String {
        val target = runCatching { java.net.InetAddress.getByName(host) }.getOrNull() as? Inet4Address ?: return com.nixuslab.notchbridge.core.util.Routes.LOCAL
        val ifaces = runCatching { NetworkInterface.getNetworkInterfaces()?.toList() }.getOrNull() ?: return com.nixuslab.notchbridge.core.util.Routes.LOCAL
        for (nif in ifaces) {
            if (!runCatching { nif.isUp && !nif.isLoopback }.getOrDefault(false)) continue
            for (ia in nif.interfaceAddresses) {
                val local = ia.address as? Inet4Address ?: continue
                if (com.nixuslab.notchbridge.core.util.Routes.sameSubnet(local.address, target.address, ia.networkPrefixLength.toInt())) {
                    return com.nixuslab.notchbridge.core.util.Routes.transport(nif.name)
                }
            }
        }
        return com.nixuslab.notchbridge.core.util.Routes.LOCAL
    }

    /** 켜져 있는 USB 테더링 인터페이스의 주소(없으면 빈 목록) — "USB로 연결됨" 표시와 진단용. */
    fun usbAddresses(): List<LocalAddress> = localIpv4().filter { com.nixuslab.notchbridge.core.util.Routes.transport(it.interfaceName) == com.nixuslab.notchbridge.core.util.Routes.USB }

    private fun rank(name: String): Int = when {
        name.startsWith("wlan") -> 0
        name.startsWith("swlan") || name.startsWith("ap") -> 1
        name.startsWith("eth") -> 2
        name.startsWith("rmnet") || name.startsWith("ccmni") -> 9
        else -> 5
    }
}

object StorageInfo {
    /** 임시(.partial) 영역과 공유 저장소 중 더 작은 여유 공간. */
    fun availableBytes(context: Context): Long {
        val cache = context.cacheDir.usableSpace
        @Suppress("DEPRECATION")
        val shared = runCatching { Environment.getExternalStorageDirectory().usableSpace }.getOrDefault(cache)
        return minOf(cache, shared)
    }
}
