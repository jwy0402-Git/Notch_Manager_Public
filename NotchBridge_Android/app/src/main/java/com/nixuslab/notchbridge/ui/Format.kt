package com.nixuslab.notchbridge.ui

import com.nixuslab.notchbridge.core.store.Direction
import com.nixuslab.notchbridge.core.transfer.ErrorCode
import com.nixuslab.notchbridge.core.transfer.TransferState
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

object Format {
    /** 화면 표기(v0.1.3 B5): "v0.1.3 (Build 5)" — 빌드 번호를 모르는 개발 빌드는 "v0.1.3 (개발 빌드)". */
    fun versionLabel(versionName: String = com.nixuslab.notchbridge.BuildConfig.VERSION_NAME, build: Int = com.nixuslab.notchbridge.BuildConfig.NB_RELEASE_BUILD): String =
        if (build > 0) "v$versionName (Build $build)" else "v$versionName (개발 빌드)"

    fun bytes(n: Long): String {
        if (n < 0) return "크기 알 수 없음"
        if (n < 1024) return "$n B"
        val units = listOf("KB", "MB", "GB", "TB")
        var v = n / 1024.0
        var i = 0
        while (v >= 1024 && i < units.lastIndex) {
            v /= 1024
            i++
        }
        return if (v >= 100) String.format(Locale.US, "%.0f %s", v, units[i]) else String.format(Locale.US, "%.1f %s", v, units[i])
    }

    /** 지문 앞 8자를 "ABCD 1234"로 보여 준다(양쪽 화면에서 비교). */
    fun shortCode(fingerprint: String): String {
        val c = fingerprint.take(8).uppercase()
        return if (c.length == 8) c.substring(0, 4) + " " + c.substring(4) else c
    }

    fun time(ms: Long): String {
        if (ms <= 0) return "-"
        val now = Calendar.getInstance()
        val then = Calendar.getInstance().apply { timeInMillis = ms }
        val sameDay = now.get(Calendar.YEAR) == then.get(Calendar.YEAR) && now.get(Calendar.DAY_OF_YEAR) == then.get(Calendar.DAY_OF_YEAR)
        val pattern = if (sameDay) "HH:mm" else "M/d HH:mm"
        return SimpleDateFormat(pattern, Locale.KOREA).format(Date(ms))
    }

    /** "폴더 Project_Package · 파일 148개 · 2.3 GB"(FOLDER_TRANSFER_CONTRACT §2). */
    fun folder(root: String, fileCount: Int, totalBytes: Long): String = "폴더 $root · 파일 ${fileCount}개 · ${bytes(totalBytes)}"

    /** 승인 창·알림의 요청 요약 줄: 폴더마다 한 줄, 낱개 파일은 이름. */
    fun requestLines(request: com.nixuslab.notchbridge.core.server.IncomingRequest, maxLoose: Int = 5): List<String> {
        val lines = request.folders.map { "• " + folder(it.root, it.fileCount, it.totalBytes) }.toMutableList()
        val loose = request.looseFiles
        loose.take(maxLoose).forEach { lines += "• ${it.fileName} · ${bytes(it.size)}" }
        if (loose.size > maxLoose) lines += "… 외 ${loose.size - maxLoose}개"
        return lines
    }

    fun state(state: TransferState, direction: Direction): String = when (state) {
        TransferState.READY -> "준비 중"
        TransferState.QUEUED -> "대기 중"
        TransferState.WAITING_FOR_DEVICE -> "기기 연결 중"
        TransferState.WAITING_FOR_APPROVAL -> if (direction == Direction.SEND) "상대 수락 대기" else "수락 대기"
        TransferState.TRANSFERRING -> if (direction == Direction.SEND) "보내는 중" else "받는 중"
        TransferState.VERIFYING -> "검증 중"
        TransferState.COMPLETED -> "완료"
        TransferState.FAILED -> "실패"
        TransferState.CANCELLED -> "취소됨"
    }
}

/** §7 오류 코드의 사용자 메시지와 복구 방법. */
object Messages {
    fun title(code: ErrorCode): String = when (code) {
        ErrorCode.DEVICE_NOT_FOUND -> "기기를 찾지 못했습니다"
        ErrorCode.DEVICE_OFFLINE -> "기기가 응답하지 않습니다"
        ErrorCode.NETWORK_UNREACHABLE -> "네트워크에 연결할 수 없습니다"
        ErrorCode.PERMISSION_DENIED -> "권한이 없습니다"
        ErrorCode.CONNECTION_REJECTED -> "상대가 전송을 받지 않았습니다"
        ErrorCode.TLS_VERIFICATION_FAILED -> "기기 인증서가 신뢰한 것과 다릅니다"
        ErrorCode.PROTOCOL_INCOMPATIBLE -> "호환되지 않는 기기입니다"
        ErrorCode.TRANSFER_INTERRUPTED -> "전송이 중단되었습니다"
        ErrorCode.TRANSFER_CANCELLED -> "전송이 취소되었습니다"
        ErrorCode.FILE_NOT_FOUND -> "원본 파일을 찾을 수 없습니다"
        ErrorCode.FILE_ACCESS_REVOKED -> "파일 접근 권한이 만료되었습니다"
        ErrorCode.STORAGE_INSUFFICIENT -> "저장 공간이 부족하거나 저장에 실패했습니다"
        ErrorCode.CHECKSUM_MISMATCH -> "파일 무결성 검증에 실패했습니다"
        ErrorCode.PORT_CONFLICT -> "기본 포트(53317)를 다른 앱이 쓰고 있습니다"
    }

    fun recovery(code: ErrorCode): String = when (code) {
        ErrorCode.DEVICE_NOT_FOUND -> "같은 Wi-Fi인지 확인하고 새로고침하거나, IP로 직접 추가하세요."
        ErrorCode.DEVICE_OFFLINE -> "상대 기기에서 NotchBridge(또는 LocalSend) 수신이 켜져 있는지 확인한 뒤 다시 시도하세요."
        ErrorCode.NETWORK_UNREACHABLE -> "Wi-Fi 연결을 확인하세요. 공용 Wi-Fi·게스트망은 기기 간 연결을 막을 수 있습니다."
        ErrorCode.PERMISSION_DENIED -> "설정 > 앱 > NotchBridge에서 권한을 확인하세요."
        ErrorCode.CONNECTION_REJECTED -> "상대 화면에서 수락했는지 확인하세요. 상대가 다른 전송 중이면 끝난 뒤 다시 시도하세요."
        ErrorCode.TLS_VERIFICATION_FAILED -> "같은 기기가 맞는지 확인하세요. 상대 앱을 다시 설치했다면 신뢰를 해제하고 다시 연결하세요."
        ErrorCode.PROTOCOL_INCOMPATIBLE -> "상대 앱을 최신 버전으로 업데이트하세요(LocalSend 프로토콜 v2 필요)."
        ErrorCode.TRANSFER_INTERRUPTED -> "연결 상태를 확인하고 다시 시도하세요."
        ErrorCode.TRANSFER_CANCELLED -> "필요하면 다시 보내세요."
        ErrorCode.FILE_NOT_FOUND -> "파일이 삭제·이동되지 않았는지 확인하고 다시 공유하세요."
        ErrorCode.FILE_ACCESS_REVOKED -> "갤러리나 내 파일에서 다시 공유해 주세요."
        ErrorCode.STORAGE_INSUFFICIENT -> "받는 기기의 공간을 확보한 뒤 다시 시도하세요."
        ErrorCode.CHECKSUM_MISMATCH -> "전송 중 데이터가 손상되었습니다. 다시 보내세요."
        ErrorCode.PORT_CONFLICT -> "다른 포트로 자동 전환했습니다. 계속 문제가 되면 이 폰의 LocalSend 수신을 끄세요."
    }
}
