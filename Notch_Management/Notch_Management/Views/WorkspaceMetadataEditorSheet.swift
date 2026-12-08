import SwiftUI

struct WorkspaceMetadataEditorSheet: View {
    let heading: String
    @Binding var title: String
    @Binding var tags: String
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.l) {
            VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                Text(heading)
                    .font(DS.Typography.labelMedium)
                    .foregroundStyle(DS.Color.primary)
                Text("어떤 작업 상태인지 나중에도 알아볼 수 있게 표시합니다.")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Color.tertiary)
            }

            editorField(
                label: "제목",
                placeholder: "예: 디자인 집중 작업",
                text: $title
            )
            editorField(
                label: "해시태그",
                placeholder: "#업무 #디자인 (쉼표도 사용 가능)",
                text: $tags
            )

            HStack {
                Spacer()
                Button("취소", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("저장", action: onSave)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Spacing.xl)
        .frame(width: 440)
    }

    private func editorField(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            Text(label)
                .font(DS.Typography.captionSemibold)
                .foregroundStyle(DS.Color.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(DS.Typography.labelSmall)
                .padding(.horizontal, DS.Spacing.s)
                .frame(height: 32)
                .background(DS.Color.surfacePrimary)
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.input, style: .continuous))
                .overlay(editorBorder)
        }
    }

    private var editorBorder: some View {
        RoundedRectangle(cornerRadius: DS.Radius.input, style: .continuous)
            .stroke(DS.Color.surfaceBorder, lineWidth: 0.5)
    }
}
