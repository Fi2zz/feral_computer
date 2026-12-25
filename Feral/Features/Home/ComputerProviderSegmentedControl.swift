import SwiftUI

/// Home 顶栏的 provider 分段：分段按钮本身 44pt 高，与左右圆形工具按钮等高。
struct ComputerProviderSegmentedControl: View {
    @Binding var selection: RemoteProvider

    private let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ComputerProviderSwitch.orderedProviders, id: \.self) { provider in
                Button {
                    selection = provider
                } label: {
                    Text(ComputerProviderSwitch.title(for: provider))
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                        .background {
                            if selection == provider {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.primary.opacity(0.12))
                                    .padding(2)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ComputerProviderSwitch.title(for: provider))
                .accessibilityAddTraits(selection == provider ? .isSelected : [])
            }
        }
        .frame(height: 44)
        .background(Color.secondary.opacity(0.06), in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color.secondary.opacity(0.15), lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.provider.segmented")
    }
}
