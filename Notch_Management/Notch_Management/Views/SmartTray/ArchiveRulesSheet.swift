import SwiftUI
import AppKit

// MARK: - Smart Transfer Shelf — 아카이브 규칙
//
// 조건은 모두 만족해야 일치(AND). 우선순위 숫자가 작을수록 먼저. 폴더 템플릿 토큰은 미리보기로 확인한다.

struct ArchiveRulesSheet: View {
    @ObservedObject var archive: SmartArchiveController
    @Environment(\.dismiss) private var dismiss
    @State private var editing: ArchiveRule?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.m) {
            HStack {
                Text("아카이브 규칙").font(DS.Typography.sectionHeader)
                Spacer()
                Button("규칙 추가") { editing = Self.newRule(priority: (archive.rules.map(\.priority).max() ?? 0) + 1) }
                    .buttonStyle(GlassNavChipStyle(isSelected: true))
            }
            Text("규칙과 맞는 파일은 그 폴더로 정리하도록 제안합니다. 실제 이동은 검토 화면에서 승인할 때만 합니다.")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Color.tertiary)
            if let rule = editing {
                ArchiveRuleEditor(rule: rule, root: archive.archiveRoot.path, collections: archive.collections,
                                  onSave: { archive.saveRule($0); editing = nil },
                                  onCancel: { editing = nil })
            } else if archive.rules.isEmpty {
                EmptyStateView(icon: "list.bullet.rectangle", title: "규칙이 없습니다",
                               subtitle: "예: 이름에 '어린이집' 또는 S25에서 받은 사진 → Family/Childcare/연/월")
            } else {
                ScrollView {
                    VStack(spacing: DS.Spacing.xs) {
                        ForEach(archive.rules) { rule in row(rule) }
                    }
                }
            }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(GlassNavChipStyle(isSelected: false))
            }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 560, height: 520)
    }

    private func row(_ rule: ArchiveRule) -> some View {
        HStack(spacing: DS.Spacing.s) {
            Toggle("", isOn: Binding(get: { rule.enabled }, set: { on in
                var updated = rule
                updated.enabled = on
                archive.saveRule(updated)
            }))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text("\(rule.priority). \(rule.name)").font(DS.Typography.labelSmall)
                Text(Self.summary(rule, collections: archive.collections)).font(DS.Typography.caption).foregroundStyle(DS.Color.tertiary).lineLimit(2)
            }
            Spacer()
            Button("편집") { editing = rule }.buttonStyle(.plain).foregroundStyle(DS.Color.accent)
            Button { archive.deleteRule(rule) } label: { Image(systemName: "trash") }
                .buttonStyle(.plain)
                .foregroundStyle(DS.Color.tertiary)
                .help("규칙 삭제(파일은 그대로)")
        }
        .font(DS.Typography.caption)
        .padding(DS.Spacing.s)
        .glassSurface(cornerRadius: DS.Radius.surface)
    }

    static func newRule(priority: Int) -> ArchiveRule {
        ArchiveRule(name: "새 규칙", category: "Family", conditions: ArchiveRuleConditions(fileKinds: [.photo]),
                    template: "{root}/{category}/{yyyy}/{yyyy-MM}", priority: priority)
    }

    static func summary(_ rule: ArchiveRule, collections: [ArchiveCollectionSummary] = []) -> String {
        let c = rule.conditions
        var parts: [String] = []
        if !c.fileKinds.isEmpty { parts.append(c.fileKinds.map(\.label).joined(separator: "·")) }
        if let p = c.filenamePattern, !p.isEmpty { parts.append("파일명 \(p)") }
        if let d = c.sourceDevice, !d.isEmpty { parts.append("기기 \(d)") }
        if c.from != nil || c.to != nil { parts.append("기간 지정") }
        if let t = c.tag, !t.isEmpty { parts.append("태그 \(t)") }
        if c.radiusMeters != nil { parts.append("위치 반경 \(Int(c.radiusMeters ?? 0))m") }
        let target = rule.targetCollectionID.map { id in
            " → 모음 '\(collections.first { $0.id == id }?.collection.name ?? "삭제된 모음")'에 추가 제안"
        } ?? " → \(rule.template)"
        return (parts.isEmpty ? "조건 없음(일치하지 않음)" : parts.joined(separator: ", ")) + target
    }
}

struct ArchiveRuleEditor: View {
    @State var rule: ArchiveRule
    let root: String
    /// 대상 모음 선택지(v0.1.2_B3) — 고르면 일치하는 파일을 그 모음에 "추가 제안"(이동 없음, 승인 후 소속).
    var collections: [ArchiveCollectionSummary] = []
    let onSave: (ArchiveRule) -> Void
    let onCancel: () -> Void
    @State private var useDates = false
    @State private var from = Date()
    @State private var to = Date()
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var radius = ""

    var body: some View {
        Form {
            TextField("이름", text: $rule.name)
            TextField("카테고리({category})", text: $rule.category)
            HStack {
                Text("형식")
                ForEach(ArchiveFileKind.allCases, id: \.self) { kind in
                    Toggle(kind.label, isOn: Binding(get: { rule.conditions.fileKinds.contains(kind) }, set: { on in
                        if on { rule.conditions.fileKinds.append(kind) } else { rule.conditions.fileKinds.removeAll { $0 == kind } }
                    }))
                    .toggleStyle(.checkbox)
                }
            }
            TextField("파일명(* 와일드카드, 없으면 포함)", text: optional(\.filenamePattern))
            TextField("보낸 기기 이름에 포함", text: optional(\.sourceDevice))
            TextField("태그", text: optional(\.tag))
            Toggle("촬영일(없으면 수신일) 기간", isOn: $useDates)
            if useDates {
                HStack {
                    DatePicker("시작", selection: $from, displayedComponents: .date)
                    DatePicker("끝", selection: $to, displayedComponents: .date)
                }
            }
            HStack {
                TextField("위도", text: $latitude)
                TextField("경도", text: $longitude)
                TextField("반경 m", text: $radius)
            }
            Picker("결과", selection: $rule.targetCollectionID) {
                Text("폴더 정리 제안(아래 템플릿)").tag(String?.none)
                ForEach(collections) { summary in
                    Text("모음 '\(summary.collection.name)'에 추가 제안").tag(Optional(summary.id))
                }
            }
            TextField("폴더 템플릿", text: $rule.template)
                .disabled(rule.targetCollectionID != nil)
            Text("미리보기: \(preview)")
                .font(DS.Typography.monoSmall)
                .foregroundStyle(DS.Color.tertiary)
                .lineLimit(2)
            Stepper("우선순위 \(rule.priority) (작을수록 먼저)", value: $rule.priority, in: 1...99)
            if rule.conditions.count == 0 || validCoordinates == false {
                Text(rule.conditions.count == 0 ? "조건이 하나 이상 있어야 합니다" : "위도·경도·반경은 숫자로 모두 입력하세요")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.warning)
            }
            HStack {
                Spacer()
                Button("취소", action: onCancel)
                Button("저장") { onSave(finalRule) }
                    .disabled(finalRule.conditions.count == 0 || rule.name.isEmpty || validCoordinates == false)
            }
        }
        .font(DS.Typography.caption)
        .onAppear {
            useDates = rule.conditions.from != nil || rule.conditions.to != nil
            from = rule.conditions.from ?? Date()
            to = rule.conditions.to ?? Date()
            latitude = rule.conditions.latitude.map { String($0) } ?? ""
            longitude = rule.conditions.longitude.map { String($0) } ?? ""
            radius = rule.conditions.radiusMeters.map { String(Int($0)) } ?? ""
        }
    }

    private var validCoordinates: Bool? {
        let fields = [latitude, longitude, radius].map { $0.trimmingCharacters(in: .whitespaces) }
        if fields.allSatisfy(\.isEmpty) { return nil }
        guard let lat = Double(fields[0]), let lon = Double(fields[1]), let r = Double(fields[2]), r > 0 else { return false }
        return ArchiveGeo.isValid(latitude: lat, longitude: lon)
    }

    private var finalRule: ArchiveRule {
        var result = rule
        let calendar = Calendar.current
        result.conditions.from = useDates ? calendar.startOfDay(for: min(from, to)) : nil
        result.conditions.to = useDates ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(from, to))) : nil
        if validCoordinates == true {
            result.conditions.latitude = Double(latitude.trimmingCharacters(in: .whitespaces))
            result.conditions.longitude = Double(longitude.trimmingCharacters(in: .whitespaces))
            result.conditions.radiusMeters = Double(radius.trimmingCharacters(in: .whitespaces))
        } else {
            result.conditions.latitude = nil
            result.conditions.longitude = nil
            result.conditions.radiusMeters = nil
        }
        return result
    }

    private var preview: String {
        var sample = ArchiveStore.newRecord(for: ArchiveInboxFile(path: "/tray/sample.jpg", name: "sample.jpg", size: 1,
                                                                   addedAt: Date(), origin: "Galaxy S25 Ultra", isDirectory: false))
        sample.metadata.captureDate = Date()
        return ArchiveTemplate.render(rule.template, root: root, category: rule.category, record: sample).abbreviatingTilde + "/"
    }

    private func optional(_ keyPath: WritableKeyPath<ArchiveRuleConditions, String?>) -> Binding<String> {
        Binding(get: { rule.conditions[keyPath: keyPath] ?? "" },
                set: { rule.conditions[keyPath: keyPath] = $0.isEmpty ? nil : $0 })
    }
}
