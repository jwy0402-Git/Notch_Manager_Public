import Foundation

// MARK: - Smart Archive — 스키마와 마이그레이션
//
// `PRAGMA user_version`으로 버전을 관리한다. 각 마이그레이션은 트랜잭션 하나다(실패하면 이전 버전 그대로).
// 실제 파일 내용은 저장하지 않는다 — 경로·메타데이터·이력만 둔다.

nonisolated enum ArchiveSchema {
    static let currentVersion = 8

    /// 열려 있는 DB를 최신 스키마로 올린다. 이미 최신이면 아무것도 하지 않는다(여러 번 불러도 안전).
    /// 이미 데이터가 있는 파일 DB(v1 이상)는 올리기 전에 같은 폴더에 `<이름>.v<버전>-backup`을 한 번 남긴다.
    static func migrate(_ db: ArchiveDatabase) throws {
        let version = try db.perform { $0.userVersion }
        guard version < currentVersion else { return }
        if version >= 1 { backUp(db, version: version) }
        if version < 1 {
            try db.transaction { db in
                try db.executeScript(v1)
                try db.setUserVersion(1)
            }
        }
        if version < 2 {
            try db.transaction { db in
                try db.executeScript(v2)
                try db.setUserVersion(2)
            }
        }
        if version < 3 {
            try db.transaction { db in
                try applyV3(db)
                try db.setUserVersion(3)
            }
        }
        if version < 4 {
            try db.transaction { db in
                try applyV4(db)
                try db.setUserVersion(4)
            }
        }
        if version < 5 {
            try db.transaction { db in
                try applyV5(db)
                try db.setUserVersion(5)
            }
        }
        if version < 6 {
            try db.transaction { db in
                try applyV6(db)
                try db.setUserVersion(6)
            }
        }
        if version < 7 {
            try db.transaction { db in
                try applyV7(db)
                try db.setUserVersion(7)
            }
        }
        if version < 8 {
            try db.transaction { db in
                try applyV8(db)
                try db.setUserVersion(8)
            }
        }
    }

    /// v8 (v0.1.3 Build 9) — 폴더 항목 안 파일의 분석·논리 분류. 표를 추가만 한다(기존 표는 바꾸지 않음 — B8 이하가 열어도 그대로 동작).
    /// 폴더는 여전히 레코드 하나다. 안의 파일은 (폴더 레코드, NFC 상대 경로)로 가리키고 `file_records`에 넣지 않는다 —
    /// 보관 계획·백업·모음 개수가 폴더 안 파일을 낱개 항목으로 세지 않게.
    /// - `nested_scans`: 폴더마다 마지막 분석 상태·개수.
    /// - `nested_entries`: 폴더 안 파일의 메타데이터 캐시(크기·수정 시각이 같으면 다시 읽지 않는다). 제외한 항목은 사유와 함께 남긴다.
    /// - `nested_members`: 논리 분류 — 상위 모음 안에서 한 파일은 세부 모음 하나(PK). 파일은 옮기지 않는다.
    /// - `classification_applications`: 분류 적용 한 번(되돌리기 단위). `batch_id`는 낱개 파일 쪽 저널 묶음.
    static func applyV8(_ db: ArchiveDatabase) throws {
        try applyV7(db)
        try db.executeScript(v8)
    }

    static let v8 = """
    CREATE TABLE IF NOT EXISTS nested_scans (
        folder_file_id TEXT PRIMARY KEY REFERENCES file_records(id) ON DELETE CASCADE,
        state TEXT NOT NULL,
        root_path TEXT,
        file_count INTEGER NOT NULL DEFAULT 0,
        folder_count INTEGER NOT NULL DEFAULT 0,
        total_bytes INTEGER NOT NULL DEFAULT 0,
        excluded_count INTEGER NOT NULL DEFAULT 0,
        error TEXT,
        scanned_at REAL
    );
    CREATE TABLE IF NOT EXISTS nested_entries (
        folder_file_id TEXT NOT NULL REFERENCES file_records(id) ON DELETE CASCADE,
        relative_path TEXT NOT NULL,
        size INTEGER NOT NULL DEFAULT 0,
        modified_ns INTEGER NOT NULL DEFAULT 0,
        ext TEXT NOT NULL DEFAULT '',
        capture_date REAL,
        capture_source TEXT NOT NULL DEFAULT 'unknown',
        gps_lat REAL,
        gps_lon REAL,
        sha256 TEXT,
        exclusion TEXT,
        updated_at REAL NOT NULL,
        PRIMARY KEY (folder_file_id, relative_path)
    );
    CREATE TABLE IF NOT EXISTS classification_applications (
        id TEXT PRIMARY KEY,
        parent_collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        mode TEXT NOT NULL,
        method TEXT,
        batch_id TEXT,
        created_json TEXT,
        nested_count INTEGER NOT NULL DEFAULT 0,
        direct_count INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        undone_at REAL
    );
    CREATE TABLE IF NOT EXISTS nested_members (
        parent_collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        folder_file_id TEXT NOT NULL REFERENCES file_records(id) ON DELETE CASCADE,
        relative_path TEXT NOT NULL,
        collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        application_id TEXT,
        created_at REAL NOT NULL,
        PRIMARY KEY (parent_collection_id, folder_file_id, relative_path)
    );
    CREATE INDEX IF NOT EXISTS idx_nested_members_collection ON nested_members(collection_id);
    CREATE INDEX IF NOT EXISTS idx_nested_members_application ON nested_members(application_id);
    CREATE INDEX IF NOT EXISTS idx_classification_applications_parent ON classification_applications(parent_collection_id, created_at);
    """

    /// v7 (v0.1.3 Build 7) — Smart Backup. 표를 추가만 한다(기존 표는 바꾸지 않음 — B6 이하가 열어도 그대로 동작).
    /// 백업의 기준은 외장 매체의 매니페스트다. 여기에는 이 Mac의 상태만: 대상(북마크·볼륨 UUID)·프로필·작업 기록·검사 요약·정리 작업·해시 캐시.
    static func applyV7(_ db: ArchiveDatabase) throws {
        try applyV6(db)
        try db.executeScript(v7)
    }

    static let v7 = """
    CREATE TABLE IF NOT EXISTS backup_destinations (
        id TEXT PRIMARY KEY,
        backup_root_id TEXT NOT NULL,
        volume_uuid TEXT,
        volume_name TEXT NOT NULL,
        mount_path TEXT NOT NULL,
        root_relative_path TEXT NOT NULL,
        bookmark BLOB,
        file_system TEXT NOT NULL,
        capabilities_json TEXT,
        last_verified_at REAL,
        availability TEXT NOT NULL,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE UNIQUE INDEX IF NOT EXISTS backup_destinations_root ON backup_destinations(backup_root_id);
    CREATE TABLE IF NOT EXISTS backup_profiles (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        destination_id TEXT NOT NULL,
        profile_json TEXT NOT NULL,
        revision INTEGER NOT NULL,
        enabled INTEGER NOT NULL DEFAULT 1,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE TABLE IF NOT EXISTS backup_sessions (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        profile_id TEXT,
        profile_revision INTEGER,
        profile_snapshot_json TEXT,
        destination_id TEXT,
        backup_root_id TEXT,
        generation_sequence INTEGER,
        state TEXT NOT NULL,
        started_at REAL NOT NULL,
        completed_at REAL,
        items_total INTEGER NOT NULL DEFAULT 0,
        items_copied INTEGER NOT NULL DEFAULT 0,
        items_reused INTEGER NOT NULL DEFAULT 0,
        items_verified INTEGER NOT NULL DEFAULT 0,
        items_failed INTEGER NOT NULL DEFAULT 0,
        bytes_expected INTEGER NOT NULL DEFAULT 0,
        bytes_written INTEGER NOT NULL DEFAULT 0,
        summary_json TEXT,
        error TEXT
    );
    CREATE INDEX IF NOT EXISTS backup_sessions_started ON backup_sessions(started_at);
    CREATE TABLE IF NOT EXISTS backup_scans (
        id TEXT PRIMARY KEY,
        root_path TEXT NOT NULL,
        destination_id TEXT,
        managed INTEGER NOT NULL DEFAULT 0,
        state TEXT NOT NULL,
        started_at REAL NOT NULL,
        completed_at REAL,
        report_json TEXT
    );
    CREATE INDEX IF NOT EXISTS backup_scans_started ON backup_scans(started_at);
    CREATE TABLE IF NOT EXISTS backup_cleanup_operations (
        id TEXT PRIMARY KEY,
        scan_id TEXT,
        destination_id TEXT,
        backup_root_id TEXT,
        state TEXT NOT NULL,
        approved_at REAL,
        started_at REAL,
        completed_at REAL,
        entries_json TEXT NOT NULL,
        validation_json TEXT,
        result_json TEXT
    );
    CREATE TABLE IF NOT EXISTS backup_hash_cache (
        path TEXT NOT NULL,
        size INTEGER NOT NULL,
        modified_ns INTEGER NOT NULL,
        file_identity TEXT NOT NULL DEFAULT '',
        sha256 TEXT NOT NULL,
        updated_at REAL NOT NULL,
        PRIMARY KEY (path, size, modified_ns, file_identity)
    );
    """

    /// v6 (v0.1.2 Build 4) — 유사 사진 연속 검토. 추가만 하며 다시 실행해도 안전하다.
    /// - `similar_groups`: 분석 시점의 유사 사진 그룹 목록(키·순서·구성·추천 보존본·근거) — 큰 목록을 바로 열고, 재시작 뒤 같은 그룹 ID로 위치를 복원.
    /// - `similar_selections`: 사진별 선택(keep / quarantine / undecided). 그룹이 아니라 (모음, 파일) 단위라 재분석으로 그룹 구성이
    ///   바뀌어도 사용자 선택이 남는다. 그룹 상태(검토 완료·건너뜀)는 기존 `review_decisions`(그룹 키 단위)를 쓴다.
    static func applyV6(_ db: ArchiveDatabase) throws {
        try applyV5(db)
        try db.executeScript(v6)
    }

    static let v6 = """
    CREATE TABLE IF NOT EXISTS similar_groups (
        collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        group_key TEXT NOT NULL,
        ordinal INTEGER NOT NULL,
        kind TEXT NOT NULL,
        file_ids TEXT NOT NULL,
        recommended_id TEXT,
        reasons TEXT NOT NULL DEFAULT '[]',
        first_capture REAL,
        analyzed_at REAL NOT NULL,
        PRIMARY KEY (collection_id, group_key)
    );
    CREATE INDEX IF NOT EXISTS similar_groups_order ON similar_groups(collection_id, ordinal);
    CREATE TABLE IF NOT EXISTS similar_selections (
        collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        file_id TEXT NOT NULL REFERENCES file_records(id) ON DELETE CASCADE,
        selection TEXT NOT NULL,
        apply_error TEXT,
        updated_at REAL NOT NULL,
        PRIMARY KEY (collection_id, file_id)
    );
    """

    /// v5 (v0.1.2_B3 동일 빌드 수리 2차) — 수신함 숨김 · 보존 고정 · 세부 모음 · 중복 격리 · Auto-Review. 추가만 하며 다시 실행해도 안전하다.
    /// - `file_records.inbox_hidden_at`: 수신함에서 숨긴 시각(파일은 그대로). `keep_pinned`: 사용자가 보존본으로 고정.
    ///   둘 다 `update(record)` 전체 행 쓰기에 넣지 않는다 — 전용 UPDATE로만 쓴다(오래된 행 사본이 사용자 지정을 덮지 않게).
    /// - `collections.parent_id`: 세부 모음(하위 폴더)의 상위 모음. 상위를 지우려면 세부 모음이 비어 있어야 한다(코드에서 확인).
    /// - `quarantine_entries`: 중복 정리 보관함(격리 파일 · 대표본 · 원래 경로 · 상태). 상태는 이동 확정과 같은 트랜잭션에서 바뀐다.
    /// - `collection_reviews` · `file_features` · `review_decisions`: Auto-Review 상태, 파일별 분석 캐시(증분), 유사 사진 검토 결정.
    static func applyV5(_ db: ArchiveDatabase) throws {
        try applyV4(db)
        func hasColumn(_ table: String, _ column: String) throws -> Bool {
            try db.scalarInt("SELECT COUNT(*) FROM pragma_table_info('\(table)') WHERE name = '\(column)'") > 0
        }
        if try !hasColumn("file_records", "inbox_hidden_at") {
            try db.execute("ALTER TABLE file_records ADD COLUMN inbox_hidden_at REAL")
        }
        if try !hasColumn("file_records", "keep_pinned") {
            try db.execute("ALTER TABLE file_records ADD COLUMN keep_pinned INTEGER NOT NULL DEFAULT 0")
        }
        if try !hasColumn("collections", "parent_id") {
            try db.execute("ALTER TABLE collections ADD COLUMN parent_id TEXT REFERENCES collections(id)")
        }
        try db.executeScript(v5)
    }

    static let v5 = """
    CREATE INDEX IF NOT EXISTS collections_parent ON collections(parent_id);
    CREATE TABLE IF NOT EXISTS quarantine_entries (
        file_id TEXT PRIMARY KEY REFERENCES file_records(id) ON DELETE CASCADE,
        representative_id TEXT REFERENCES file_records(id) ON DELETE SET NULL,
        collection_id TEXT REFERENCES collections(id) ON DELETE SET NULL,
        reason TEXT NOT NULL,
        original_path TEXT NOT NULL,
        quarantine_path TEXT NOT NULL,
        size INTEGER NOT NULL DEFAULT 0,
        sha256 TEXT,
        state TEXT NOT NULL,
        batch_id TEXT,
        quarantined_at REAL NOT NULL,
        resolved_at REAL,
        reclaimed_bytes INTEGER
    );
    CREATE INDEX IF NOT EXISTS quarantine_entries_state ON quarantine_entries(state);
    CREATE TABLE IF NOT EXISTS collection_reviews (
        collection_id TEXT PRIMARY KEY REFERENCES collections(id) ON DELETE CASCADE,
        state TEXT NOT NULL,
        trigger TEXT NOT NULL,
        algorithm_version INTEGER NOT NULL DEFAULT 0,
        requested_at REAL NOT NULL,
        started_at REAL,
        finished_at REAL,
        error TEXT,
        summary_json TEXT
    );
    CREATE TABLE IF NOT EXISTS file_features (
        file_id TEXT PRIMARY KEY REFERENCES file_records(id) ON DELETE CASCADE,
        version INTEGER NOT NULL,
        content_sha TEXT,
        dhash INTEGER,
        feature BLOB,
        sharpness REAL,
        pixel_width INTEGER,
        pixel_height INTEGER,
        metadata_score INTEGER,
        edited INTEGER NOT NULL DEFAULT 0,
        computed_at REAL NOT NULL
    );
    CREATE TABLE IF NOT EXISTS review_decisions (
        collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        group_key TEXT NOT NULL,
        kind TEXT NOT NULL,
        decision TEXT NOT NULL,
        keeper_id TEXT,
        decided_at REAL NOT NULL,
        PRIMARY KEY (collection_id, group_key)
    );
    """

    /// v4 (v0.1.2_B3 동일 빌드 수리) — 물리 소유 모음과 재분류 저널. 다시 실행해도 안전하다.
    /// - `file_records.primary_collection_id`: 파일이 실제로 들어 있는 모음(한 파일 = 한 위치). 다른 모음 소속은 가상(복사 없음).
    ///   전체 행을 다시 쓰는 `update(record)`에는 넣지 않는다 — 오래된 행 사본이 사용자 지정을 덮지 않도록 전용 UPDATE로만 쓴다.
    /// - `archive_operations.change_json`: 이동이 확정되는 같은 트랜잭션에서 적용할 소속·물리 모음·모음 이름/폴더(전·후 상태).
    /// - `archive_operations.undo_of`: Undo 작업이 되돌리는 원래 작업 — 복구가 Undo를 끝내도 원래 작업의 `undone_by`를 채운다.
    /// v3 표가 빠진 채 user_version만 3인 DB(작업 중간 빌드)도 여기서 v3 표를 먼저 다시 만든다.
    static func applyV4(_ db: ArchiveDatabase) throws {
        try applyV3(db)
        func hasColumn(_ table: String, _ column: String) throws -> Bool {
            try db.scalarInt("SELECT COUNT(*) FROM pragma_table_info('\(table)') WHERE name = '\(column)'") > 0
        }
        if try !hasColumn("file_records", "primary_collection_id") {
            try db.execute("ALTER TABLE file_records ADD COLUMN primary_collection_id TEXT REFERENCES collections(id) ON DELETE SET NULL")
        }
        if try !hasColumn("archive_operations", "change_json") {
            try db.execute("ALTER TABLE archive_operations ADD COLUMN change_json TEXT")
        }
        if try !hasColumn("archive_operations", "undo_of") {
            try db.execute("ALTER TABLE archive_operations ADD COLUMN undo_of TEXT")
        }
        try db.execute("CREATE INDEX IF NOT EXISTS file_records_primary_collection ON file_records(primary_collection_id)")
    }

    /// v3 — 모음(Collection)·소속·제외, 규칙의 대상 모음. 다시 실행해도 안전하다(IF NOT EXISTS, 열 존재 확인):
    /// 작업 중간 빌드가 설치돼 user_version이 먼저 올라간 DB에서도 이 단계는 같은 결과를 낸다.
    static func applyV3(_ db: ArchiveDatabase) throws {
        try db.executeScript(v3)
        let hasTarget = try db.scalarInt("SELECT COUNT(*) FROM pragma_table_info('archive_rules') WHERE name = 'target_collection_id'") > 0
        if !hasTarget { try db.execute("ALTER TABLE archive_rules ADD COLUMN target_collection_id TEXT") }
    }

    static let v3 = """
    CREATE TABLE IF NOT EXISTS collections (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        name_key TEXT NOT NULL,
        note TEXT,
        cover_file_id TEXT,
        archive_folder TEXT,
        date_subfolders INTEGER NOT NULL DEFAULT 0,
        origin TEXT NOT NULL DEFAULT 'user',
        legacy_key TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE UNIQUE INDEX IF NOT EXISTS collections_name_key ON collections(name_key);
    CREATE UNIQUE INDEX IF NOT EXISTS collections_legacy_key ON collections(legacy_key) WHERE legacy_key IS NOT NULL;
    CREATE TABLE IF NOT EXISTS collection_members (
        collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        file_id TEXT NOT NULL REFERENCES file_records(id) ON DELETE CASCADE,
        source TEXT NOT NULL,
        reason TEXT,
        created_at REAL NOT NULL,
        PRIMARY KEY (collection_id, file_id)
    );
    CREATE INDEX IF NOT EXISTS collection_members_file ON collection_members(file_id);
    CREATE TABLE IF NOT EXISTS collection_exclusions (
        collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
        file_id TEXT NOT NULL REFERENCES file_records(id) ON DELETE CASCADE,
        created_at REAL NOT NULL,
        PRIMARY KEY (collection_id, file_id)
    );
    """

    /// 백업 실패는 마이그레이션을 막지 않는다(각 단계는 트랜잭션이라 실패하면 이전 버전 그대로) — 로그만 남긴다.
    static func backUp(_ db: ArchiveDatabase, version: Int) {
        guard let url = db.url else { return }
        let target = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent).v\(version)-backup")
        guard !FileManager.default.fileExists(atPath: target.path) else { return }
        do {
            try db.perform { try $0.execute("VACUUM INTO ?", [.text(target.path)]) }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        } catch {
            NSLog("[SmartArchive] pre-migration backup failed (v%d): %@", version, "\(error)")
        }
    }

    /// v2 — 수신함 유입 시각(보관 기간 기준). 전송 수신 기록이 있는 파일은 그 시각으로 채우고, 나머지는 비워 둔다
    /// (앱이 파일 시스템 근거로 채운다 — 마이그레이션 시각이나 생성일을 유입 시각으로 쓰지 않는다).
    static let v2 = """
    ALTER TABLE file_records ADD COLUMN inbox_entered_at REAL;
    ALTER TABLE file_records ADD COLUMN inbox_entered_source TEXT;
    UPDATE file_records SET
        inbox_entered_at = (SELECT MIN(i.transferred_at) FROM transfer_items i JOIN transfer_sessions s ON s.id = i.session_id
                            WHERE i.file_id = file_records.id AND s.direction = 'received' AND i.status = 'completed'),
        inbox_entered_source = 'transfer'
    WHERE EXISTS (SELECT 1 FROM transfer_items i JOIN transfer_sessions s ON s.id = i.session_id
                  WHERE i.file_id = file_records.id AND s.direction = 'received' AND i.status = 'completed');
    """

    static let v1 = """
    CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);

    CREATE TABLE file_records (
        id TEXT PRIMARY KEY,
        file_name TEXT NOT NULL,
        current_path TEXT,
        original_path TEXT NOT NULL,
        last_known_path TEXT NOT NULL,
        archive_path TEXT,
        size INTEGER NOT NULL DEFAULT 0,
        is_directory INTEGER NOT NULL DEFAULT 0,
        sha256 TEXT,
        quick_hash TEXT,
        source TEXT NOT NULL,
        source_device TEXT,
        session_id TEXT,
        received_at REAL NOT NULL,
        lifecycle TEXT NOT NULL,
        location_status TEXT NOT NULL,
        bookmark BLOB,
        volume_uuid TEXT,
        last_verified REAL,
        uti TEXT,
        ext TEXT,
        capture_date REAL,
        capture_offset TEXT,
        capture_source TEXT,
        gps_lat REAL,
        gps_lon REAL,
        fs_created REAL,
        fs_modified REAL,
        width INTEGER,
        height INTEGER,
        duration REAL,
        analysis_state TEXT NOT NULL DEFAULT 'pending',
        analysis_attempts INTEGER NOT NULL DEFAULT 0,
        analysis_error TEXT,
        category TEXT,
        tags TEXT NOT NULL DEFAULT ''
    );
    CREATE UNIQUE INDEX file_records_current_path ON file_records(current_path) WHERE current_path IS NOT NULL;
    CREATE INDEX file_records_sha ON file_records(sha256);
    CREATE INDEX file_records_lifecycle ON file_records(lifecycle);
    CREATE INDEX file_records_size ON file_records(size);

    CREATE TABLE transfer_sessions (
        id TEXT PRIMARY KEY,
        direction TEXT NOT NULL,
        peer_alias TEXT NOT NULL,
        peer_fingerprint TEXT NOT NULL,
        local_device TEXT NOT NULL,
        started_at REAL NOT NULL,
        completed_at REAL,
        file_count INTEGER NOT NULL,
        total_bytes INTEGER NOT NULL,
        result TEXT NOT NULL,
        error_code TEXT
    );
    CREATE INDEX transfer_sessions_started ON transfer_sessions(started_at);

    CREATE TABLE transfer_items (
        id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL REFERENCES transfer_sessions(id) ON DELETE CASCADE,
        file_id TEXT REFERENCES file_records(id) ON DELETE SET NULL,
        file_name TEXT NOT NULL,
        size INTEGER NOT NULL,
        mime TEXT NOT NULL,
        ext TEXT NOT NULL,
        transferred_at REAL NOT NULL,
        source_path TEXT,
        destination_path TEXT,
        status TEXT NOT NULL,
        error_code TEXT,
        sha256 TEXT
    );
    CREATE INDEX transfer_items_session ON transfer_items(session_id);
    CREATE INDEX transfer_items_time ON transfer_items(transferred_at);
    CREATE INDEX transfer_items_file ON transfer_items(file_id);

    CREATE TABLE transfer_tombstones (item_id TEXT PRIMARY KEY, deleted_at REAL NOT NULL);

    CREATE VIRTUAL TABLE history_fts USING fts5(item_id UNINDEXED, body, tokenize='trigram');

    CREATE TABLE archive_operations (
        id TEXT PRIMARY KEY,
        batch_id TEXT NOT NULL,
        file_id TEXT NOT NULL,
        kind TEXT NOT NULL,
        source_path TEXT NOT NULL,
        destination_path TEXT NOT NULL,
        temp_path TEXT,
        cross_volume INTEGER NOT NULL,
        expected_sha TEXT,
        state TEXT NOT NULL,
        error TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL,
        undone_by TEXT
    );
    CREATE INDEX archive_operations_state ON archive_operations(state);
    CREATE INDEX archive_operations_batch ON archive_operations(batch_id);

    CREATE TABLE archive_rules (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        category TEXT NOT NULL,
        conditions TEXT NOT NULL,
        template TEXT NOT NULL,
        priority INTEGER NOT NULL,
        enabled INTEGER NOT NULL,
        created_at REAL NOT NULL
    );

    CREATE TABLE classification_decisions (
        proposal_key TEXT PRIMARY KEY,
        decision TEXT NOT NULL,
        decided_at REAL NOT NULL
    );
    """
}
