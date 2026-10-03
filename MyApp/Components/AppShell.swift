import SwiftUI

/// Every top-level screen reachable from the drawer.
enum AppSection: String, CaseIterable, Identifiable {
    case today, commitments, days, search, settings, diagnostics

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .today: "Today"
        case .commitments: "Commitments"
        case .days: "Days"
        case .search: "Search"
        case .settings: "Settings"
        case .diagnostics: "Diagnostics"
        }
    }

    var symbol: String {
        switch self {
        case .today: "sun.max"
        case .commitments: "checklist"
        case .days: "calendar"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        case .diagnostics: "waveform.path.ecg"
        }
    }

    static let primary: [AppSection] = [.today, .commitments, .days, .search]
    static let pinned: [AppSection] = [.settings, .diagnostics]
}

extension EnvironmentValues {
    /// Opens the drawer; nil when the sidebar is permanently visible.
    @Entry var openDrawer: (() -> Void)? = nil
    /// The model, for the status pill every root screen carries.
    @Entry var shellModel: RecorderViewModel? = nil
}

/// The app's navigation: a slide-out drawer on iPhone in portrait, a
/// permanent sidebar (NavigationSplitView) on iPad and in landscape.
struct AppShell: View {
    var model: RecorderViewModel
    @State private var selection: AppSection = .today
    @State private var isDrawerOpen: Bool
    @State private var dragOffset: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    init(model: RecorderViewModel, startsWithDrawerOpen: Bool = false) {
        self.model = model
        _isDrawerOpen = State(initialValue: startsWithDrawerOpen)
    }

    private var usesSidebar: Bool {
        horizontalSizeClass == .regular || verticalSizeClass == .compact
    }

    var body: some View {
        Group {
            if usesSidebar {
                NavigationSplitView {
                    DrawerContent(model: model, selection: selection, onSelect: select)
                        .navigationSplitViewColumnWidth(Theme.drawerWidth)
                        .toolbar(.hidden, for: .navigationBar)
                } detail: {
                    screen(for: selection)
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                drawerLayout
            }
        }
        .environment(\.shellModel, model)
        .tint(Theme.brandSolid)
    }

    // MARK: Drawer

    private var drawerLayout: some View {
        ZStack(alignment: .leading) {
            screen(for: selection)
                .environment(\.openDrawer, { setDrawer(open: true) })
                .accessibilityHidden(isDrawerOpen)

            if isDrawerOpen {
                Theme.scrim
                    .ignoresSafeArea()
                    .opacity(scrimOpacity)
                    .onTapGesture { setDrawer(open: false) }
                    .transition(.opacity)
                    .accessibilityLabel("Close menu")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { setDrawer(open: false) }
            }

            if isDrawerOpen {
                DrawerContent(model: model, selection: selection, onSelect: select)
                    .frame(width: Theme.drawerWidth)
                    .frame(maxHeight: .infinity)
                    .background(Theme.background.ignoresSafeArea())
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(Theme.border).frame(width: 1).ignoresSafeArea()
                    }
                    .offset(x: min(0, dragOffset))
                    .transition(.move(edge: .leading))
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape) { setDrawer(open: false) }
                    .gesture(dismissDrag)
            }
        }
        .animation(Theme.motion, value: isDrawerOpen)
    }

    /// Fades as the drawer is dragged closed.
    private var scrimOpacity: Double {
        1 + Double(min(0, dragOffset)) / Theme.drawerWidth
    }

    /// Swipe the drawer back toward the leading edge to dismiss.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in dragOffset = value.translation.width }
            .onEnded { value in
                let shouldClose = value.translation.width < -Theme.drawerWidth / 3
                    || value.predictedEndTranslation.width < -Theme.drawerWidth / 2
                withAnimation(Theme.motion) {
                    dragOffset = 0
                    if shouldClose { isDrawerOpen = false }
                }
            }
    }

    private func setDrawer(open: Bool) {
        withAnimation(Theme.motion) {
            dragOffset = 0
            isDrawerOpen = open
        }
    }

    private func select(_ section: AppSection) {
        selection = section
        setDrawer(open: false)
    }

    // MARK: Screens

    @ViewBuilder
    private func screen(for section: AppSection) -> some View {
        switch section {
        case .today: TodayView(model: model)
        case .commitments: CommitmentsView(model: model)
        case .days: DaysView(model: model)
        case .search: SearchView(model: model)
        case .settings: SettingsView(model: model, isRoot: true)
        case .diagnostics:
            NavigationStack {
                DiagnosticsView(model: model)
                    .rootScreenChrome()
            }
        }
    }
}

/// Header, primary destinations, then Settings and Diagnostics pinned at
/// the bottom. The selected item sits on a low-opacity brand-gradient pill.
struct DrawerContent: View {
    var model: RecorderViewModel
    let selection: AppSection
    let onSelect: (AppSection) -> Void

    var body: some View {
        // Scrolls only when the height is too short (landscape); otherwise
        // Settings and Diagnostics stay pinned at the bottom.
        GeometryReader { proxy in
            ScrollView {
                content
                    .frame(minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Theme.background)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                Text("All-Day Recorder")
                    .font(Theme.Typography.screenTitle)
                    .foregroundStyle(Theme.textPrimary)
                Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(Theme.Typography.timestamp)
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, Theme.Spacing.screen)
            .padding(.top, Theme.Spacing.xl)
            .padding(.bottom, Theme.Spacing.xl)

            VStack(spacing: Theme.Spacing.xs) {
                ForEach(AppSection.primary) { section in
                    item(section)
                }
            }
            .padding(.horizontal, Theme.Spacing.m)

            Spacer(minLength: Theme.Spacing.xl)

            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.horizontal, Theme.Spacing.screen)
                .padding(.bottom, Theme.Spacing.s)

            VStack(spacing: Theme.Spacing.xs) {
                ForEach(AppSection.pinned) { section in
                    item(section)
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.bottom, Theme.Spacing.l)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func item(_ section: AppSection) -> some View {
        let isSelected = section == selection
        return Button {
            onSelect(section)
        } label: {
            HStack(spacing: Theme.Spacing.m) {
                Image(systemName: section.symbol)
                    .font(.body.weight(.medium))
                    .frame(width: 24)
                    .foregroundStyle(isSelected ? Theme.brandSolid : Theme.textSecondary)
                Text(section.title)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Theme.brandSolid : Theme.textPrimary)
                Spacer()
                if section == .commitments, !model.suggestedCommitments.isEmpty {
                    Text("\(model.suggestedCommitments.count)")
                        .font(Theme.Typography.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.onBrand)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.brandGradient, in: .capsule)
                        .accessibilityLabel("\(model.suggestedCommitments.count) to review")
                }
            }
            .padding(.horizontal, Theme.Spacing.m)
            .padding(.vertical, Theme.Spacing.m)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: Theme.Radius.control)
                        .fill(Theme.brandGradient.opacity(0.14))
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// What every root screen carries: the menu button (drawer mode only) and
/// the status pill under the navigation bar.
private struct RootScreenChrome: ViewModifier {
    @Environment(\.openDrawer) private var openDrawer
    @Environment(\.shellModel) private var model

    func body(content: Content) -> some View {
        content
            .toolbar {
                if let openDrawer {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: openDrawer) {
                            Image(systemName: "line.3.horizontal")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                        }
                        .accessibilityLabel("Menu")
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let model {
                    StatusPillBar(model: model)
                }
            }
    }
}

extension View {
    func rootScreenChrome() -> some View {
        modifier(RootScreenChrome())
    }
}

#Preview("Drawer open") {
    AppShell(model: RecorderViewModel(), startsWithDrawerOpen: true)
}

#Preview("Drawer open · Dark") {
    AppShell(model: RecorderViewModel(), startsWithDrawerOpen: true)
        .preferredColorScheme(.dark)
}

#Preview("Drawer") {
    DrawerContent(model: RecorderViewModel(simulatesAudio: false), selection: .today) { _ in }
        .frame(width: Theme.drawerWidth)
}
