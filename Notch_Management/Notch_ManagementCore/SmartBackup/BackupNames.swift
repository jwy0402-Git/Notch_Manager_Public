import Foundation

// MARK: - Smart Backup 이름 정리 (v0.1.3 B7)
//
// B4 폴더 경로 규칙(`BridgeFolderPath` — NFC·예약 이름·금지 문자·끝 점/공백·길이)을 기준으로 하되, 거부하지 않고 **바꾼다**.
// 원래 이름은 매니페스트(`originalName`)에 남긴다. 겹침 판단은 NFC 뒤 대소문자 무시(APFS 기본·exFAT·FAT32 모두 대소문자 무시).
//
// 길이 한도 = NFD로 펼친 UTF-16 255단위. 2026-11-18 디스크 이미지 실측(같은 글자를 반복해 만들 수 있는 최대 개수):
//   APFS   — "가" 127 · "é" 127 · "😀" 127 · "中" 255 · "a" 255
//   exFAT·FAT32 — "가" 149 · "é" 254 · "😀" 127 · "中" 255 · "a" 255
// NFC UTF-16 255단위(가 255자)는 APFS에서 실패한다. NFD UTF-16 255단위는 세 파일시스템 모두에서 만들어진다.
// 주의: Swift `String ==`·Set·Dictionary는 정준 동치(NFD == NFC)로 비교한다 — "바뀌었는지"는 스칼라(UTF-8 바이트)로 본다.

nonisolated enum BackupNames {
    /// 구성 요소 하나의 최대 길이(NFD UTF-16 단위).
    static let maxComponentUnits = 255
    /// 확장자로 보존할 최대 길이 — 이보다 길면 확장자로 보지 않는다(이름 전체를 자른다).
    static let maxExtensionUnits = 32
    /// 금지 문자(Windows·FAT 규칙 + 경로 구분자). 제어 문자 U+0000–001F·U+007F도 바꾼다.
    static let forbiddenScalars: Set<Unicode.Scalar> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
    static let replacement = "_"

    /// 구성 요소 하나를 백업 매체에 쓸 수 있는 이름으로 바꾼다. 같은 입력이면 항상 같은 결과이고, 결과를 다시 넣어도 바뀌지 않는다.
    /// 순서: NFC → 금지·제어 문자 `_` → 끝 점·공백 제거 → 예약·숨김 메타데이터 이름이면 앞에 `_` → 비면 `_` → 길이(확장자 보존).
    static func sanitizeComponent(_ raw: String) -> String {
        var name = trimmingTrailingDotsAndSpaces(replacingForbidden(BridgeFolderPath.nfc(raw)))
        if needsPrefix(name) { name = replacement + name }
        if name.isEmpty { return replacement }
        if units(name) > maxComponentUnits {
            let parts = splitExtension(name)
            name = fitted(stem: parts.stem, ext: parts.ext)
        }
        return BridgeFolderPath.nfc(name)
    }

    /// 겹침 판단 키(NFC + 소문자). 같은 폴더에서 키가 같으면 같은 이름으로 본다.
    static func foldKey(_ name: String) -> String {
        BridgeFolderPath.nfc(BridgeFolderPath.nfc(name).lowercased())
    }

    /// 논리 경로(`/` 구분)의 구성 요소마다 정리한다. 빈 구성 요소(앞뒤·연속 `/`)는 버린다.
    /// `changed`에는 실제로 바뀐 구성 요소만 담는다(NFD→NFC 정규화도 바뀐 것으로 본다 — 원래 이름을 그대로 복원할 수 있게).
    static func sanitizePath(_ logicalPath: String) -> (path: String, changed: [(original: String, sanitized: String)]) {
        var parts: [String] = []
        var changed: [(original: String, sanitized: String)] = []
        for component in BridgeFolderPath.components(logicalPath) where !component.isEmpty {
            let clean = sanitizeComponent(component)
            if !BridgeFolderPath.sameScalars(clean, component) { changed.append((component, clean)) }
            parts.append(clean)
        }
        return (parts.joined(separator: "/"), changed)
    }

    // MARK: 구성 요소 도우미

    /// NFD UTF-16 단위 수(실측 한도와 같은 기준). 문자(Character)마다 더해도 같다 — 분해는 코드 포인트 단위다.
    static func units(_ text: String) -> Int { text.decomposedStringWithCanonicalMapping.utf16.count }

    /// `이름.확장자` → (이름, 확장자). 점으로 시작하는 이름(`.bashrc`)·너무 긴 확장자는 확장자 없음으로 본다.
    static func splitExtension(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        let ext = String(name[name.index(after: dot)...])
        guard !ext.isEmpty, units(ext) <= maxExtensionUnits else { return (name, "") }
        return (String(name[..<dot]), ext)
    }

    /// `stem + suffix + .ext`가 한도에 들어가도록 stem을 문자(Character) 단위로 뒤에서 자른다(글자·이모지 결합을 쪼개지 않는다).
    static func fitted(stem: String, suffix: String = "", ext: String) -> String {
        let tail = suffix + (ext.isEmpty ? "" : "." + ext)
        let budget = maxComponentUnits - units(tail)
        var kept = ""
        var used = 0
        for character in stem {
            let size = units(String(character))
            if used + size > budget { break }
            kept.append(character)
            used += size
        }
        if tail.isEmpty { kept = trimmingTrailingDotsAndSpaces(kept) }
        if kept.isEmpty { kept = replacement }
        return kept + tail
    }

    private static func replacingForbidden(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let control = scalar.value < 0x20 || scalar.value == 0x7F
            if control || forbiddenScalars.contains(scalar) { scalars.append(contentsOf: replacement.unicodeScalars) } else { scalars.append(scalar) }
        }
        return String(scalars)
    }

    private static func trimmingTrailingDotsAndSpaces(_ text: String) -> String {
        var scalars = Array(text.unicodeScalars)
        while let last = scalars.last, last == "." || last == " " { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Windows 예약 이름(대소문자 무시, 확장자가 붙어도 — `con.txt`, `CON .txt`) 또는 모든 검사에서 건너뛰는 이름
    /// (`._*`·`.DS_Store`·`.Trashes`·`.nmbk-*`·`BackupMetadata`…) — 그대로 두면 복사한 뒤 다음 검사·검증·복원에서 보이지 않는다.
    private static func needsPrefix(_ name: String) -> Bool {
        if BackupLayout.isIgnored(name) { return true }
        var stem = Array(name.unicodeScalars.prefix { $0 != "." })
        while stem.last == " " { stem.removeLast() }
        return BridgeFolderPath.reservedNames.contains(String(String.UnicodeScalarView(stem)).uppercased())
    }

    // MARK: 겹치지 않는 이름 고르기

    /// 폴더마다 이미 쓴 이름(접은 키)을 기억하고 겹치지 않는 이름을 고른다: `이름 (1).확장자`, `(2)`…
    /// 폴더 경로도 접은 키로 비교한다(대소문자만 다른 폴더는 같은 폴더).
    nonisolated struct NameAllocator: Sendable {
        private var taken: [String: Set<String>] = [:]

        /// `taken`: 폴더 경로 → 그 폴더에 이미 있는 이름(원래 이름이든 접은 키든 상관없다 — 안에서 다시 접는다).
        init(taken: [String: Set<String>] = [:]) {
            for (directory, names) in taken {
                self.taken[Self.directoryKey(directory), default: []].formUnion(names.map(BackupNames.foldKey))
            }
        }

        func contains(_ name: String, in directory: String) -> Bool {
            taken[Self.directoryKey(directory)]?.contains(BackupNames.foldKey(name)) ?? false
        }

        /// 이미 있는 이름으로 표시한다(매체에서 읽은 기존 파일 등).
        mutating func reserve(_ name: String, in directory: String) {
            taken[Self.directoryKey(directory), default: []].insert(BackupNames.foldKey(name))
        }

        /// 정리한 이름이 비어 있으면 그대로, 겹치면 ` (n)`을 붙여(한도 안으로 줄여) 돌려주고 그 이름을 차지한다.
        mutating func allocate(_ desired: String, in directory: String) -> String {
            let name = BackupNames.sanitizeComponent(desired)
            if !contains(name, in: directory) {
                reserve(name, in: directory)
                return name
            }
            let parts = BackupNames.splitExtension(name)
            for counter in 1...100_000 {
                let candidate = BackupNames.fitted(stem: parts.stem, suffix: " (\(counter))", ext: parts.ext)
                if !contains(candidate, in: directory) {
                    reserve(candidate, in: directory)
                    return candidate
                }
            }
            let fallback = BackupNames.fitted(stem: parts.stem, suffix: " (\(UUID().uuidString.prefix(8)))", ext: parts.ext)
            reserve(fallback, in: directory)
            return fallback
        }

        static func directoryKey(_ directory: String) -> String {
            BackupNames.foldKey(BridgeFolderPath.components(directory).filter { !$0.isEmpty }.joined(separator: "/"))
        }
    }
}

typealias BackupNameAllocator = BackupNames.NameAllocator
