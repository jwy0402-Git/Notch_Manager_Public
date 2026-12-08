package com.nixuslab.notchbridge.core.util

/**
 * 전송 경로의 종류(v0.1.3 B11) — 네트워크 인터페이스 이름으로 가른다. 기록에 남는 값은 Mac·Windows와 같은 낱말을 쓴다.
 * USB 테더링은 휴대폰과 PC 사이에 IP 망(RNDIS·NCM)을 만든다 — 그 위에서는 기존 mTLS 전송을 그대로 쓴다(인증을 건너뛰지 않는다).
 * 여기서는 "어느 인터페이스로 나갔는가"만 말한다. USB 케이블이 꽂혀 있다는 것만으로 USB라고 하지 않는다.
 */
object Routes {
    const val LOCAL = "local"
    const val USB = "usb"
    const val VPN = "vpn"

    /** 인터페이스 이름 → 경로. 모르는 이름은 "local"(같은 네트워크). */
    fun transport(interfaceName: String?): String {
        val name = interfaceName?.lowercase() ?: return LOCAL
        return when {
            name.startsWith("rndis") || name.startsWith("usb") || name.startsWith("ncm") -> USB
            name.startsWith("tun") || name.startsWith("ppp") || name.startsWith("wg") || name.startsWith("ipsec") -> VPN
            else -> LOCAL
        }
    }

    /** 두 IPv4 주소가 같은 서브넷인가(접두사 길이 0~32). 길이가 다르거나 접두사가 범위를 벗어나면 false. */
    fun sameSubnet(a: ByteArray, b: ByteArray, prefixLength: Int): Boolean {
        if (a.size != 4 || b.size != 4 || prefixLength !in 0..32) return false
        var bits = prefixLength
        for (i in 0 until 4) {
            if (bits <= 0) return true
            val mask = if (bits >= 8) 0xFF else (0xFF shl (8 - bits)) and 0xFF
            if ((a[i].toInt() and mask) != (b[i].toInt() and mask)) return false
            bits -= 8
        }
        return true
    }

    /** 화면 문구. */
    fun label(route: String?): String = when {
        route == null -> ""
        route.startsWith(USB) -> "USB"
        route.startsWith(VPN) -> "VPN"
        route.startsWith("remote") -> "원격"
        else -> "같은 네트워크"
    }
}
