import SwiftUI

@MainActor
func getRootViewController() throws -> UIViewController {
    guard let rootViewController = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive })?
        .windows
        .first(where: { $0.isKeyWindow })?
        .rootViewController else {
        throw NSError(domain: "AppError", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unable to get root view controller"])
    }
    return rootViewController
}

extension Button where Label == Text {
    /// A dismissal-only action in an alert or confirmation dialog.
    init(dismissing title: LocalizedStringKey, role: ButtonRole? = nil) {
        self.init(title, role: role) {
            // SwiftUI dismisses the presentation without changing the draft.
        }
    }
}

// Keep reading and editing surfaces comfortable in expanded windows. The
// outer frame preserves the full navigation/scroll container on compact widths.
extension View {
    func gaiaReadableContent(maxWidth: CGFloat = 820) -> some View {
        self.frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
    }
}

/// A settings value that wraps below its label before either becomes cramped.
struct GaiaDetailLabel: View {
    let title: String
    let value: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
        layout {
            Text(title).foregroundStyle(.primary)
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Constrain list rows, not their scroll viewport. This keeps the indicator at
/// the window edge and lets native search/navigation own their safe-area insets.
private struct GaiaReadableListModifier: ViewModifier {
    let maxWidth: CGFloat
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        // Keep the same view identity while Duo folds or a window resizes.
        // Compact phones retain the system's default list margins.
        GeometryReader { geometry in
            let insets = geometry.safeAreaInsets
            let availableWidth = max(0, geometry.size.width - insets.leading - insets.trailing)
            let margin = max(20, (availableWidth - maxWidth) / 2)
            let usesReadableMargins = horizontalSizeClass == .regular
                || UIDevice.current.userInterfaceIdiom == .pad
                || ProcessInfo.processInfo.isiOSAppOnMac
            content
                .contentMargins(.leading, usesReadableMargins ? insets.leading + margin : nil, for: .scrollContent)
                .contentMargins(.trailing, usesReadableMargins ? insets.trailing + margin : nil, for: .scrollContent)
        }
    }
}

private struct GaiaLibraryTitleModifier: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.navigationBarTitleDisplayMode(
            UIDevice.current.userInterfaceIdiom == .phone && horizontalSizeClass != .regular
                ? .large : .inline
        )
    }
}

extension View {
    func gaiaLibraryTitleDisplayMode() -> some View {
        modifier(GaiaLibraryTitleModifier())
    }

    func gaiaReadableListContent(maxWidth: CGFloat = 820) -> some View {
        modifier(GaiaReadableListModifier(maxWidth: maxWidth))
    }
}

extension SearchFieldPlacement {
    /// Expanded windows use toolbar search; compact phones keep their drawer.
    static func gaiaLibrary(horizontalSizeClass: UserInterfaceSizeClass?) -> SearchFieldPlacement {
        if horizontalSizeClass == .regular || UIDevice.current.userInterfaceIdiom == .pad || ProcessInfo.processInfo.isiOSAppOnMac {
            return .toolbar
        }
        return .navigationBarDrawer(displayMode: .automatic)
    }
}

/// A navigation-style action for list rows that present a sheet or change the selected view.
struct GaiaDisclosureButton: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let icon: String
    let count: Int?
    let action: () -> Void

    init(_ title: String, icon: String, count: Int? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.count = count
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Label {
                    Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    if !typeSize.isAccessibilitySize {
                        Image(systemName: icon).foregroundStyle(.tint).accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 0)
                if let count {
                    Text(count, format: .number).foregroundStyle(Color.primary.opacity(0.72)).monospacedDigit().fixedSize()
                }
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
    }
}

/// A compact empty state for one section within a larger list.
struct GaiaListEmptyState: View {
    let title: String
    let icon: String
    let description: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(description).font(.subheadline).foregroundStyle(Color.primary.opacity(0.72))
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: 130)
        .accessibilityElement(children: .combine)
    }
}
