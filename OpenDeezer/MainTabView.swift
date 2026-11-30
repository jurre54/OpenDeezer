import SwiftUI
import UIKit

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
            .safeAreaInset(edge: .top, spacing: 0) {
                UpdateBanner()
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: player.hasNowPlaying)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: updates.hasUpdate)
            .overlay(alignment: .bottom) { downloadToast }
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: downloads.status)
            .sheet(isPresented: $showNowPlaying) {
                NowPlayingView()
                    .presentationDragIndicator(.visible)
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
                .ignoresSafeArea(.container, edges: .bottom)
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
