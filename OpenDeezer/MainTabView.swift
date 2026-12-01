import SwiftUI
import UIKit
import SliderControl

/// Apple-Music-style shell: Home / Search / Library tabs with the now-playing
/// mini player docked above the tab bar. On iOS 26 it's the system
/// `tabViewBottomAccessory` (native Liquid-Glass dock that sits *above* the tab
/// bar and morphs with it); on 17–25 it's anchored above UIKit's native tab bar.
/// Tapping it opens the full Now Playing sheet.
struct MainTabView: View {
    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var updates: UpdateStore
    @EnvironmentObject private var downloads: DownloadStore

    private enum Tab { case home, search, library }
    @State private var selectedTab: Tab = .home
    @State private var showNowPlaying = false

    var body: some View {
        content
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: player.hasNowPlaying)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: updates.hasUpdate)
            .overlay(alignment: .bottom) { downloadToast }
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: downloads.status)
            .fullScreenSheet(ignoresSafeArea: true, isPresented: $showNowPlaying) { safeArea in
                NowPlayingView()
            }
            .task { updates.checkOnce() }
    }

    /// Transient download-status note (saved path / error / in-flight), docked
    /// low so it clears the tab bar and mini player. Tap to dismiss.
    @ViewBuilder private var downloadToast: some View {
        if let status = downloads.status {
            Text(status)
                .font(.footnote)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(maxWidth: 360)
                .glassPill()
                .padding(.horizontal, 24)
                .padding(.bottom, player.hasNowPlaying ? Palette.miniPlayerHeight + 90 : 90)
                .onTapGesture { downloads.dismiss() }
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder private var content: some View {
        if #available(iOS 26.0, *) {
            tabs
                .tabViewBottomAccessory {
                    if player.hasNowPlaying {
                        MiniPlayerView(accessory: true) { showNowPlaying = true }
                    }
                }
        } else {
            LegacyTabView(showNowPlaying: $showNowPlaying)
                .ignoresSafeArea(.container, edges: .vertical)
        }
    }

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            NavigationStack { HomeView() }
                .tabItem { Label("Home", systemImage: "house.fill") }
                .tag(Tab.home)

            NavigationStack { SearchView() }
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
                .tag(Tab.search)

            NavigationStack { LibraryView() }
                .tabItem { Label("Library", systemImage: "music.note.list") }
                .tag(Tab.library)
        }
    }
}

struct LegacyTabView: UIViewControllerRepresentable {
    @Binding var showNowPlaying: Bool

    @EnvironmentObject private var player: PlayerController
    @EnvironmentObject private var session: SessionStore
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var updates: UpdateStore
    @EnvironmentObject private var downloads: DownloadStore

    func makeUIViewController(context: Context) -> LegacyTabContainerController {
        let controller = LegacyTabContainerController()
        update(controller)
        return controller
    }

    func updateUIViewController(_ controller: LegacyTabContainerController, context: Context) {
        update(controller)
    }

    private func update(_ controller: LegacyTabContainerController) {
        controller.update(
            hasNowPlaying: player.hasNowPlaying,
            showNowPlaying: $showNowPlaying,
            player: player,
            session: session,
            library: library,
            updates: updates,
            downloads: downloads
        )
    }
}

final class LegacyTabContainerController: UIViewController {
    private let tabs = UITabBarController()
    private var miniPlayerHost: UIHostingController<AnyView>?
    private var hasConfiguredTabs = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        addChild(tabs)
        view.addSubview(tabs.view)
        tabs.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            tabs.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tabs.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tabs.view.topAnchor.constraint(equalTo: view.topAnchor),
            tabs.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        tabs.didMove(toParent: self)
    }

    func update(
        hasNowPlaying: Bool,
        showNowPlaying: Binding<Bool>,
        player: PlayerController,
        session: SessionStore,
        library: LibraryStore,
        updates: UpdateStore,
        downloads: DownloadStore
    ) {
        loadViewIfNeeded()
        if !hasConfiguredTabs {
            let screens: [(String, String, AnyView)] = [
                ("Home", "house.fill", AnyView(NavigationStack { HomeView() })),
                ("Search", "magnifyingglass", AnyView(NavigationStack { SearchView() })),
                ("Library", "music.note.list", AnyView(NavigationStack { LibraryView() }))
            ]
            tabs.viewControllers = screens.map { title, symbol, screen in
                let root = screen
                    .environmentObject(player)
                    .environmentObject(session)
                    .environmentObject(library)
                    .environmentObject(updates)
                    .environmentObject(downloads)
                let host = UIHostingController(rootView: root)
                host.tabBarItem = UITabBarItem(title: title, image: UIImage(systemName: symbol), selectedImage: nil)
                return host
            }
            hasConfiguredTabs = true
        }

        if let miniPlayerHost {
            miniPlayerHost.rootView = AnyView(
                MiniPlayerView { showNowPlaying.wrappedValue = true }
                    .environmentObject(player)
            )
        } else {
            let host = UIHostingController(
                rootView: AnyView(
                    MiniPlayerView { showNowPlaying.wrappedValue = true }
                        .environmentObject(player)
                )
            )
            host.view.backgroundColor = .clear
            host.view.translatesAutoresizingMaskIntoConstraints = false
            addChild(host)
            view.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
                host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
                host.view.bottomAnchor.constraint(equalTo: tabs.tabBar.topAnchor, constant: -8),
                host.view.heightAnchor.constraint(equalToConstant: Palette.miniPlayerHeight)
            ])
            host.didMove(toParent: self)
            miniPlayerHost = host
        }

        miniPlayerHost?.view.isHidden = !hasNowPlaying
        let extraBottom = hasNowPlaying ? Palette.miniPlayerHeight + 16 : 0
        for controller in tabs.viewControllers ?? [] {
            controller.additionalSafeAreaInsets.bottom = extraBottom
        }
    }
}

// A full-screen cover with a pull-down dismissal gesture.
extension View {
    @ViewBuilder
    func fullScreenSheet<Content: View, Background: View>(
        ignoresSafeArea: Bool = false,
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder background: @escaping () -> Background
    ) -> some View {
            self
                .fullScreenCover(isPresented: isPresented) {
                    FullScreenSheet(ignoresSafeArea: ignoresSafeArea, content: content, background: background)
                }
        }
}


struct FullScreenSheet<Content: View, Background: View>: View {
    var ignoresSafeArea: Bool
    @ViewBuilder var content: (UIEdgeInsets) -> Content
    @ViewBuilder var background: Background
    /// View Properties
    @Environment(\.dismiss) var dismiss
    @State private var offset: CGFloat = 0
    @State private var scrollDisabled: Bool = false
    var body: some View {
        content()
            .scrollDisabled (scrollDisabled)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .offset(y: offset)
            .gesture(
                CustomPanGesture { gesture in
                    let state = gesture.state
                    let halfHeight = windowSize.height / 2

                    let translation = min(max (gesture.translation(in: gesture.view).y, 0), windowSize.height)
                    let velocity = min(max (gesture.velocity (in: gesture.view).y / 5, 0), halfHeight)
                    
                    switch state {
                    case .began:
                        scrollDisabled = true
                        offset = translation
                    case .changed:
                        guard scrollDisabled else { return }
                        offset = translation
                    
                    case .ended, .cancelled, .failed:
                        /// Disabling gesture until the animation get's completed gesture.isEnabled = false
                        if (translation + velocity) > halfHeight {
                            /// Closing and removing full-screen-cover
                            withAnimation(.snappy(duration: 0.3, extraBounce: 0)) {
                                offset = windowSize.height
                            }
                            Task {
                                try? await Task.sleep(for: .seconds (0.3))
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction (transaction) {
                                    dismiss()
                                }
                            }
                        } else {
                            /// Resetting
                            withAnimation(.snappy(duration: 0.3, extraBounce: 0)) {
                                offset = 0
                            }

                            Task {
                                try? await Task.sleep(for: .seconds (0.3))
                                scrollDisabled = false
                                gesture.isEnabled = true
                            }
                        }
                    default: ()
                    }
                }
            )
            .presentationBackground {
                background()
                    .offset(y: offset)
            }
            .ignoresSafeArea(.container, edges: ignoresSafeArea ? .all : [])
    }


    var windowSize: CGSize {
        if let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow {
            return window.screen.bounds.size
        }
        
        return .zero
    }
    var safeArea: CGSize {
        if let window = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.keyWindow {
            return window.screen.bounds.size
        }

        return .zero
    }
}


struct CustomPanGesture: UIGestureRecognizer, Representable {
    var handle: (UIPanGestureRecognizer) -> ()

    func makeCoordinator (converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let gesture = UIPanGestureRecognizer()
        gesture.delegate = context.coordinator
        return gesture
    }
    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
    
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        handle(recognizer)
    }

    class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
                guard let panGesture = gestureRecognizer as? UIPanGestureRecognizer else {
                    return false
                }

                let velocity = panGesture.velocity(in: panGesture.view).y
                var offset: CGFloat = 0
                
                if let cView = otherGestureRecognizer.view as? UICollectionView {
                    offset = cView.contentOffset.y + cView.adjustedContentInset.top
                }

                if let sView = otherGestureRecognizer.view as? UIScrollView {
                    offset = sView.contentOffset.y + sView.adjustedContentInset.top
                }

                let isElligible = Int(offset) <= 1 && velocity > 0

                return isElligible
            }
    }
}
