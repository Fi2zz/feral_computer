import FeralSharedCore
import SwiftUI

/// Home 顶栏的 provider 分段：液态玻璃胶囊里两段，选中项为滑动胶囊，按钮本身 44pt 高。
struct ComputerProviderSegmentedControl: View {
    @Binding var selection: RemoteProvider

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ComputerProviderSwitch.orderedProviders, id: \.self) { provider in
                let title = ComputerProviderSwitch.title(for: provider)
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        selection = provider
                    }
                } label: {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(selection == provider ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background {
                            if selection == provider {
                                Capsule()
                                    .fill(Color.primary.opacity(0.08))
                                    .padding(3)
                                    .matchedGeometryEffect(id: "selectedProvider", in: namespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(selection == provider ? .isSelected : [])
            }
        }
        .frame(height: 44)
        .glassSurface(in: Capsule(), interactive: true)
        .animation(.snappy(duration: 0.2), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.provider.segmented")
    }
}
