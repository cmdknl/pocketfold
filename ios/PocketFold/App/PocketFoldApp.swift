import SwiftUI

@main
struct PocketFoldApp: App {
    @State private var app = AppModel()

    init() {
        Fonts.register()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @AppStorage("theme") private var themeRaw = ThemeChoice.greyBrick.rawValue

    var body: some View {
        let theme = ThemeChoice(rawValue: themeRaw) ?? .greyBrick
        Themed(theme: theme) {
            Group {
                if app.showsSetup {
                    SetupView(addingComputer: !app.hosts.isEmpty)
                } else {
                    MainLayout()
                }
            }
            // A pairing link: always asked first, on the setup screen or over the app.
            .pairingSheet(.root)
        }
        .onOpenURL { app.openPairingLink($0) }
        .preferredColorScheme(theme.forcedScheme)
        .onChange(of: phase, initial: true) { _, phase in
            switch phase {
            case .active: app.didBecomeActive()
            case .background: app.didEnterBackground()
            default: break
            }
        }
    }
}

/// Resolves the palette for the current appearance and paints the background.
private struct Themed<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    let theme: ThemeChoice
    @ViewBuilder var content: Content

    var body: some View {
        let p = theme.palette(scheme)
        ZStack {
            p.bg.ignoresSafeArea()
            content
        }
        .overlay {
            // Hide conversation content from the app switcher snapshot.
            if phase != .active {
                ZStack {
                    p.bg.ignoresSafeArea()
                    Text("POCKET").font(.dot(28)).foregroundStyle(p.fg)
                }
            }
        }
        .environment(\.palette, p)
        .tint(p.fg)
    }
}

/// Two columns when the width is regular (iPad), today's stack when it's compact (iPhone,
/// Slide Over, narrow Split View). Decided by size class, not device: multitasking can make an
/// iPad compact. Both read and write the same `AppModel.path`.
private struct MainLayout: View {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let split = sizeClass == .regular
        Group {
            if split { SplitLayout() } else { MainStack() }
        }
        .onChange(of: split, initial: true) { _, split in app.splitLayout = split }
        // Stats are fetched and kept only while an overview is the screen (or under the phone's
        // pushed screens). Here because this view outlives both layouts.
        .onChange(of: app.showOverview, initial: true) { _, on in app.overviewVisible = on }
        .onDisappear { app.overviewVisible = false }
    }
}

private struct MainStack: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.path) {
            // The phone's switch: Home (MENU) or Party as the first screen. Tower and Timeline are
            // iPad-only, so any overview is Party here.
            Group {
                if app.showOverview {
                    PhonePartyView().transition(.move(edge: .trailing))
                } else {
                    HomeView().transition(.move(edge: .leading))
                }
            }
            .clipped()
                .toolbar(.hidden, for: .navigationBar)
                .containerBackground(p.bg, for: .navigation)
                .navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
    }
}

/// The home list on the left; on the right `path[0]` as the first screen, with the rest of the
/// path pushed on top of it.
private struct SplitLayout: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p

    static let sidebarWidth: CGFloat = 360

    /// Which way the switch last moved, so screens slide the way the knob does.
    @State private var forward = true

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            ZStack {
                screen(app.overviewStop)
                    .id(app.overviewStop)
                    .transition(.asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading),
                        removal: .move(edge: forward ? .leading : .trailing)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .onChange(of: app.overviewStop) { old, new in
            forward = (app.stops.firstIndex(of: new) ?? 0) >= (app.stops.firstIndex(of: old) ?? 0)
        }
        .sheet(isPresented: Bindable(app).presentingNewQuest) { NewQuestView().pairingSheet(.newQuest) }
        // The overviews sit to the right of MENU: a two-finger swipe left moves one stop right.
        .gesture(TwoFingerSwipe(direction: .left) { step(+1) })
        .gesture(TwoFingerSwipe(direction: .right) { step(-1) })
    }

    @ViewBuilder
    private func screen(_ stop: OverviewKind?) -> some View {
        switch stop {
        case nil: columns
        case .party: PartyView()
        case .tower: TowerView()
        case .timeline: TimelineBoard()
        }
    }

    private func step(_ delta: Int) {
        withAnimation(.snappy(duration: 0.3)) { app.step(delta) }
    }

    private var columns: some View {
        HStack(spacing: 0) {
            HomeView()
                .frame(width: Self.sidebarWidth)
            Rectangle().fill(p.rule).frame(width: 2).ignoresSafeArea(edges: .bottom)
            detail
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let root = app.path.first {
            NavigationStack(path: rest) {
                RouteView(route: root)
                    .environment(\.isColumnRoot, true)
                    .navigationDestination(for: Route.self) {
                        RouteView(route: $0).environment(\.isColumnRoot, false)
                    }
            }
            // A different first screen is a different column, not a push.
            .id(root)
        } else {
            VStack {
                Spacer()
                StateMessage(title: "Nothing open.", detail: "Pick a session on the left.")
                    .frame(maxWidth: 440)
                Spacer()
                Spacer()
            }
            .foregroundStyle(p.fg)
        }
    }

    private var rest: Binding<[Route]> {
        Binding(
            get: { Array(app.path.dropFirst()) },
            set: { tail in
                if let first = app.path.first { app.path = [first] + tail }
            })
    }
}

private struct RouteView: View {
    @Environment(\.palette) private var p
    let route: Route

    var body: some View {
        Group {
            switch route {
            case .session(let id): SessionView(agentID: id)
            case .answer(let id): AnswerView(agentID: id)
            case .newSession: NewSessionView()
            case .newQuest: NewQuestView()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .containerBackground(p.bg, for: .navigation)
    }
}

// Keep the edge swipe back working with the navigation bar hidden.
extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
