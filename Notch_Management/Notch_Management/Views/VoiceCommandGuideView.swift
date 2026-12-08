import SwiftUI

// MARK: - VoiceCommandGuideView

struct VoiceCommandGuideView: View {

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: DS.Spacing.l) {
                flowSection
                commandsSection
            }
            .padding(.vertical, DS.Spacing.m)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Interaction Flow

    private var flowSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            NotchSectionHeader(title: "인터랙션 흐름", icon: "arrow.right.circle")

            HStack(spacing: 0) {
                flowStep(icon: "hands.sparkles", label: "박수\n2회")
                flowArrow
                flowStep(icon: "mic",            label: "\"wake\nup\"")
                flowArrow
                flowStep(icon: "text.bubble",    label: "명령어\n발화")
                flowArrow
                flowStep(icon: "bolt.fill",      label: "워크플로\n실행")
            }
            .padding(.horizontal, DS.Spacing.s)
            .padding(.vertical, DS.Spacing.m)
            .frame(maxWidth: .infinity)
            .background(DS.Color.surfaceSecondary)
            .clipShape(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        }
    }

    private func flowStep(icon: String, label: String) -> some View {
        VStack(spacing: DS.Spacing.xxs) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DS.Color.secondary)
                .frame(height: 20)
            Text(label)
                .font(DS.Typography.labelMicro)
                .foregroundStyle(DS.Color.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var flowArrow: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(DS.Color.tertiary.opacity(0.4))
            .padding(.bottom, DS.Spacing.l)
    }

    // MARK: - Commands List

    private var commandsSection: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.s) {
            NotchSectionHeader(title: "명령어 목록", icon: "list.bullet.rectangle")

            VStack(spacing: DS.Spacing.xs) {
                ForEach(VoiceCommandEntry.all, id: \.trigger) { entry in
                    CommandRow(entry: entry)
                }
            }
        }
    }
}

// MARK: - CommandRow

private struct CommandRow: View {

    let entry: VoiceCommandEntry

    var body: some View {
        HStack(spacing: DS.Spacing.m) {
            Image(systemName: entry.icon)
                .font(DS.Typography.labelSmall)
                .foregroundStyle(DS.Color.secondary)
                .frame(width: 18, alignment: .center)

            VStack(alignment: .leading, spacing: DS.Spacing.xxxs) {
                Text(entry.trigger)
                    .font(DS.Typography.labelSmall)
                    .foregroundStyle(DS.Color.primary)
                Text(entry.result)
                    .font(DS.Typography.labelMicro)
                    .foregroundStyle(DS.Color.tertiary)
            }

            Spacer(minLength: DS.Spacing.xs)

            Text(entry.example)
                .font(DS.Typography.monoSmall)
                .foregroundStyle(DS.Color.tertiary.opacity(0.7))
                .lineLimit(1)
        }
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
        .background(DS.Color.surfaceSecondary)
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.surface, style: .continuous))
    }
}

// MARK: - Data Model

private struct VoiceCommandEntry {
    let trigger: String
    let example: String
    let result:  String
    let icon:    String

    static let all: [VoiceCommandEntry] = [
        .init(trigger: "Focus Mode",
              example: "\"focus mode\"",
              result:  "Safari 실행 → 1280×775 배치",
              icon:    "display"),
        .init(trigger: "Recording Mode",
              example: "\"recording mode\"",
              result:  "준비 중",
              icon:    "record.circle"),
        .init(trigger: "Open Research",
              example: "\"open research\"",
              result:  "준비 중",
              icon:    "magnifyingglass"),
        .init(trigger: "Market Analysis",
              example: "\"market analysis\"",
              result:  "준비 중",
              icon:    "chart.bar"),
        .init(trigger: "Launch Streaming",
              example: "\"launch streaming\"",
              result:  "준비 중",
              icon:    "play.rectangle"),
        .init(trigger: "Restore Workstation",
              example: "\"restore workstation\"",
              result:  "워크스페이스 복원 실행",
              icon:    "clock.arrow.circlepath"),
        .init(trigger: "Cancel",
              example: "\"cancel\"",
              result:  "즉시 대기 상태 복귀",
              icon:    "xmark.circle"),
        .init(trigger: "Sleep",
              example: "\"go to sleep\"",
              result:  "30초간 박수 트리거 억제",
              icon:    "moon.zzz"),
    ]
}
