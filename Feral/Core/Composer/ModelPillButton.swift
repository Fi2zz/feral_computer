import SwiftUI

/// 顶栏模型药丸的通用外壳：外观、无障碍和 popover 行为由远程会话复用。
struct ModelPillButton<Panel: View>: View {
    let title: String
    var isEnabled = true
    @Binding var isPresented: Bool
    @ViewBuilder let panel: () -> Panel

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Text(title)
                .font(.headline.weight(.medium))
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassSurface(in: Capsule(), interactive: true)
        .disabled(!isEnabled)
        .accessibilityLabel("选择模型")
        .accessibilityValue(title)
        .popover(isPresented: $isPresented) {
            panel()
                .presentationCompactAdaptation(.popover)
        }
    }
}
