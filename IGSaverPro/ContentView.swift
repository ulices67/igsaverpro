import SwiftUI
import AVFoundation
import AVKit
import WebKit
import LocalAuthentication

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var api = APIClient()
    @State private var searchText = ""
    @State private var searchResults: [SearchUser] = []
    @State private var isSearching = false

    @State private var resolvedProfile: ResolveResponse?
    @State private var profilePosts: [PostItem] = []
    @State private var nextCursor: String = ""
    @State private var directItems: [StoryItem] = []

    // Modal de Destacadas (Item-bound atómico para evitar pantallas en negro)
    @State private var activeHighlightDetail: HighlightDetailResponse?

    // Visor Anónimo de Historias (Item-bound atómico para evitar pantallas en negro)
    @State private var activeStorySession: StoryViewerSession?

    // Hoja de Login, Configuración y Detalle de Publicación
    @State private var showingLoginSheet = false
    @State private var showingSettingsSheet = false
    @State private var activeStoryHistorySheet: StoryHistorySheetSession?
    @State private var selectedPost: PostItem?
    @State private var activeFollowList: FollowListSession?

    // Persistencia de Favoritos, Búsquedas Recientes y Privacidad
    @AppStorage("ig_fav_accounts") private var favAccountsJSON: String = "[]"
    @AppStorage("ig_recent_searches") private var recentSearchesJSON: String = "[]"
    @AppStorage("ig_christmas_mode") private var isChristmasMode: Bool = true
    @AppStorage("ig_blockblast_disguise_enabled") private var blockBlastDisguiseEnabled: Bool = true
    @State private var isBlockBlastUnlocked: Bool = false
    @AppStorage("ig_faceid_enabled") private var faceIdEnabled: Bool = true
    @AppStorage("ig_privacy_schedule_enabled") private var privacyScheduleEnabled: Bool = true

    @State private var isAppUnlocked: Bool = false
    @State private var lockCheckDate: Date = Date()

    private var isSecretScheduleActive: Bool {
        privacyScheduleEnabled && PrivacyScheduleHelper.isSecretChristmasWindow(date: lockCheckDate)
    }

    private var requiresLockScreen: Bool {
        isSecretScheduleActive || faceIdEnabled
    }

    private var favoriteAccounts: [SavedAccount] {
        guard let data = favAccountsJSON.data(using: .utf8),
              let list = try? JSONDecoder().decode([SavedAccount].self, from: data) else { return [] }
        return list
    }

    private func saveFavorites(_ list: [SavedAccount]) {
        if let data = try? JSONEncoder().encode(list),
           let str = String(data: data, encoding: .utf8) {
            favAccountsJSON = str
        }
    }

    private var recentSearches: [SavedAccount] {
        guard let data = recentSearchesJSON.data(using: .utf8),
              let list = try? JSONDecoder().decode([SavedAccount].self, from: data) else { return [] }
        return list
    }

    private func saveRecentSearches(_ list: [SavedAccount]) {
        if let data = try? JSONEncoder().encode(list),
           let str = String(data: data, encoding: .utf8) {
            recentSearchesJSON = str
        }
    }

    private func isFavorite(username: String) -> Bool {
        favoriteAccounts.contains(where: { $0.username.lowercased() == username.lowercased() })
    }

    private func toggleFavorite(account: SavedAccount) {
        var list = favoriteAccounts
        if let idx = list.firstIndex(where: { $0.username.lowercased() == account.username.lowercased() }) {
            list.remove(at: idx)
        } else {
            list.insert(account, at: 0)
            if list.count > 25 { list.removeLast() }
        }
        saveFavorites(list)
    }

    private func addRecentSearch(account: SavedAccount) {
        var list = recentSearches
        list.removeAll(where: { $0.username.lowercased() == account.username.lowercased() })
        list.insert(account, at: 0)
        if list.count > 15 { list.removeLast() }
        saveRecentSearches(list)
    }

    private func clearRecentSearches() {
        saveRecentSearches([])
    }

    var body: some View {
        ZStack {
            NavigationStack {
            ZStack {
                if isChristmasMode {
                    ZStack {
                        Color(red: 0.035, green: 0.05, blue: 0.075)
                        RadialGradient(
                            colors: [Color.red.opacity(0.22), Color.clear],
                            center: .topLeading,
                            startRadius: 10,
                            endRadius: 340
                        )
                        RadialGradient(
                            colors: [Color.green.opacity(0.20), Color.clear],
                            center: .topTrailing,
                            startRadius: 10,
                            endRadius: 340
                        )
                        RadialGradient(
                            colors: [Color.yellow.opacity(0.08), Color.clear],
                            center: .bottom,
                            startRadius: 10,
                            endRadius: 360
                        )
                    }
                    .ignoresSafeArea()
                } else {
                    Color(red: 0.04, green: 0.04, blue: 0.06).ignoresSafeArea()
                }

                ScrollView {
                    VStack(spacing: 16) {
                        headerBar
                        searchAndInputCard

                        // Sección de Favoritos
                        if !favoriteAccounts.isEmpty {
                            favoritesTrayView
                        }

                        // Sección de Búsquedas Recientes
                        if !recentSearches.isEmpty {
                            recentSearchesTrayView
                        }

                        // Conexión directa en inicio: Historias Vistas y Descargadas
                        homeStoryHistoryTrayView

                        if !searchResults.isEmpty {
                            searchResultsList
                        }
                        if let prof = resolvedProfile, let user = prof.user {
                            profileExplorerSection(user: user, prof: prof)
                        }
                        if !directItems.isEmpty {
                            directMediaListSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, isChristmasMode ? 18 : 10)
                    .padding(.bottom, 30)
                }

                if isChristmasMode {
                    ChristmasSnowOverlayView()
                        .ignoresSafeArea()
                        .allowsHitTesting(false)

                    VStack {
                        ChristmasLightsGarlandView()
                        Spacer()
                    }
                    .ignoresSafeArea(edges: .top)
                    .allowsHitTesting(false)
                }
            }
            .preferredColorScheme(.dark)
            .task {
                await api.checkStatus(silent: true)
            }
            .sheet(isPresented: $showingLoginSheet) {
                LoginSheetView(api: api)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            }
            .sheet(item: $selectedPost) { post in
                PostDetailSheetView(post: post, username: resolvedProfile?.user?.username ?? "user", api: api)
            }
            .sheet(item: $activeFollowList) { followSession in
                FollowListSheetView(
                    session: followSession,
                    api: api,
                    onSelectUser: { user in
                        activeFollowList = nil
                        selectAccount(user)
                    }
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .sheet(item: $activeHighlightDetail) { hl in
                HighlightExplorerSheetView(
                    highlight: hl,
                    api: api
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            .fullScreenCover(item: $activeStorySession) { session in
                AnonymousStoryPlayerView(
                    session: session,
                    api: api,
                    onClose: { activeStorySession = nil }
                )
            }
            .alert("Aviso", isPresented: Binding(
                get: {
                    activeStorySession == nil &&
                    activeHighlightDetail == nil &&
                    selectedPost == nil &&
                    activeFollowList == nil &&
                    !showingLoginSheet &&
                    (api.errorMessage != nil || api.toastMessage != nil)
                },
                set: { if !$0 { api.errorMessage = nil; api.toastMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(api.toastMessage ?? api.errorMessage ?? "")
            }
            .sheet(isPresented: $showingSettingsSheet) {
                SettingsSheetView(
                    api: api,
                    isChristmasMode: $isChristmasMode,
                    faceIdEnabled: $faceIdEnabled,
                    privacyScheduleEnabled: $privacyScheduleEnabled,
                    blockBlastDisguiseEnabled: $blockBlastDisguiseEnabled,
                    favAccountsJSON: $favAccountsJSON,
                    recentSearchesJSON: $recentSearchesJSON,
                    onLockToBlockBlast: {
                        showingSettingsSheet = false
                        isBlockBlastUnlocked = false
                    },
                    onOpenStoryHistory: {
                        showingSettingsSheet = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            activeStoryHistorySheet = StoryHistorySheetSession(filterUsername: nil)
                        }
                    }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(item: $activeStoryHistorySheet) { histSession in
                StoryHistorySheetView(
                    api: api,
                    filterUsername: histSession.filterUsername,
                    initialFilter: histSession.initialFilter,
                    onSelectUsername: { uname in
                        activeStoryHistorySheet = nil
                        searchText = uname
                        Task { await handleResolve() }
                    }
                )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
            }
            }

            if blockBlastDisguiseEnabled && !isBlockBlastUnlocked {
                BlockBlastDisguiseView(onUnlock: {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        isBlockBlastUnlocked = true
                    }
                })
                .transition(.opacity)
                .zIndex(1000)
            }

            if !isAppUnlocked && requiresLockScreen {
                AppPrivacyGateView(
                    isSecretChristmasMode: isSecretScheduleActive,
                    onUnlock: {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            isAppUnlocked = true
                        }
                    }
                )
                .transition(.opacity)
                .zIndex(999)
            }
        }
        .onAppear {
            lockCheckDate = Date()
            if api.isVaultLoggedIn {
                Task {
                    let res = await api.vaultSyncNow(favoritesJSON: favAccountsJSON, recentsJSON: recentSearchesJSON, showToast: false)
                    if let f = res.favoritesJSON { favAccountsJSON = f }
                    if let r = res.recentsJSON { recentSearchesJSON = r }
                }
            }
            if !requiresLockScreen {
                isAppUnlocked = true
            }
        }
        .onChange(of: scenePhase) { newPhase in
            lockCheckDate = Date()
            if newPhase == .background {
                if requiresLockScreen {
                    isAppUnlocked = false
                }
            } else if newPhase == .active {
                if !requiresLockScreen {
                    isAppUnlocked = true
                }
            }
        }
    }

    // MARK: - Header
    private var headerBar: some View {
        HStack {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(LinearGradient(
                            colors: isChristmasMode ? [.red, .pink, .green] : [.orange, .pink, .purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 42, height: 42)
                        .shadow(color: isChristmasMode ? Color.red.opacity(0.45) : Color.clear, radius: 8)
                    Image(systemName: isChristmasMode ? "snowflake" : "arrow.down.circle.fill")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("IG Saver Pro")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(isChristmasMode ? "V3.1 🎄" : "V3.1")
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundColor(isChristmasMode ? .yellow : .white.opacity(0.9))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(isChristmasMode ? Color.red.opacity(0.32) : Color.white.opacity(0.14))
                            .overlay(
                                Capsule().stroke(isChristmasMode ? Color.yellow.opacity(0.45) : Color.clear, lineWidth: 1)
                            )
                            .clipShape(Capsule())
                    }
                    Text(isChristmasMode ? "❄️ Buscador · Destacadas · Historias" : "Buscador · Destacadas · Historias Anónimas")
                        .font(.system(size: 11))
                        .foregroundColor(.gray)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                activeStoryHistorySheet = StoryHistorySheetSession(filterUsername: nil)
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.purple)
                        .frame(width: 32, height: 32)
                        .background(Color.purple.opacity(0.16))
                        .overlay(
                            Circle().stroke(Color.purple.opacity(0.4), lineWidth: 1)
                        )
                        .clipShape(Circle())
                    if !api.storyHistory.isEmpty {
                        Text("\(min(api.storyHistory.count, 99))")
                            .font(.system(size: 8, weight: .heavy))
                            .foregroundColor(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.pink)
                            .clipShape(Capsule())
                            .offset(x: 4, y: -3)
                    }
                }
            }
            Button {
                showingSettingsSheet = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.85))
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.08))
                    .overlay(
                        Circle().stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .clipShape(Circle())
            }
            Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                    isChristmasMode.toggle()
                }
            } label: {
                Text("🎄")
                    .font(.system(size: 15))
                    .frame(width: 32, height: 32)
                    .background(isChristmasMode ? Color.red.opacity(0.24) : Color.white.opacity(0.08))
                    .overlay(
                        Circle().stroke(isChristmasMode ? Color.yellow.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .clipShape(Circle())
                    .opacity(isChristmasMode ? 1.0 : 0.55)
            }
            if api.savedAccounts.count > 1 {
                Menu {
                    Section("Cambiar de Cuenta") {
                        ForEach(api.savedAccounts) { acc in
                            Button {
                                if api.sessionStatus.username?.lowercased() != acc.username.lowercased() {
                                    Task { await api.switchToAccount(acc) }
                                }
                            } label: {
                                if api.sessionStatus.username?.lowercased() == acc.username.lowercased() {
                                    Label("@\(acc.username) (Activa)", systemImage: "checkmark")
                                } else {
                                    Text("@\(acc.username)")
                                }
                            }
                        }
                    }
                    Section {
                        Button {
                            showingLoginSheet = true
                        } label: {
                            Label("Administrar Cuentas...", systemImage: "person.2.badge.gearshape")
                        }
                    }
                } label: {
                    headerAccountPill
                }
            } else {
                Button {
                    showingLoginSheet = true
                } label: {
                    headerAccountPill
                }
            }
        }
    }

    private var headerAccountPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(!api.isServiceAvailable ? Color.gray : api.sessionStatus.logged_in ? Color.green : Color.orange)
                .frame(width: 8, height: 8)
            Text(!api.isServiceAvailable ? "Sin conexión" : api.sessionStatus.logged_in ? "@\(api.sessionStatus.username ?? "Conectado")" : "Iniciar Sesión")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.white)
            if api.sessionStatus.logged_in {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.white.opacity(0.6))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.08))
        .clipShape(Capsule())
    }

    // MARK: - Search & Input Card
    private var searchAndInputCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Busca nombre, @usuario o pega link...", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .foregroundColor(.white)
                    .onSubmit {
                        Task { await handleResolve() }
                    }
                Button("Pegar") {
                    if let str = UIPasteboard.general.string {
                        searchText = str.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task { await handleResolve() }
                    }
                }
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.pink)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.pink.opacity(0.18))
                .cornerRadius(8)
            }
            .padding(13)
            .background(Color.black.opacity(0.5))
            .cornerRadius(14)

            HStack(spacing: 10) {
                Button {
                    Task { await runAccountSearch() }
                } label: {
                    HStack {
                        if isSearching { ProgressView().tint(.white) }
                        Text("🔍 Buscar Cuentas")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.white.opacity(0.1))
                    .foregroundColor(.white)
                    .cornerRadius(14)
                }

                Button {
                    Task { await handleResolve() }
                } label: {
                    HStack {
                        if api.isLoading { ProgressView().tint(.white) }
                        Text("Abrir / Descargar")
                            .font(.system(size: 14, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(LinearGradient(
                        colors: [.orange, .pink, .purple],
                        startPoint: .leading,
                        endPoint: .trailing
                    ))
                    .foregroundColor(.white)
                    .cornerRadius(14)
                }
            }
        }
        .padding(16)
        .background(Color(red: 0.1, green: 0.1, blue: 0.14))
        .cornerRadius(20)
    }

    // MARK: - Bandeja de Favoritos
    private var favoritesTrayView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "star.fill")
                    .foregroundColor(.yellow)
                    .font(.system(size: 12))
                Text("CUENTAS FAVORITAS (\(favoriteAccounts.count))")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.yellow)
                Spacer()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(favoriteAccounts) { fav in
                        Button {
                            selectSavedAccount(fav)
                        } label: {
                            VStack(spacing: 4) {
                                AsyncImage(url: api.proxyURL(for: fav.profile_pic, filename: "\(fav.username)_fav.jpg")) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Color.yellow.opacity(0.2)
                                }
                                .frame(width: 54, height: 54)
                                .clipShape(Circle())
                                .overlay(
                                    Circle().stroke(Color.yellow, lineWidth: 2)
                                )

                                Text("@\(fav.username)")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.white)
                                    .frame(width: 66)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(red: 0.1, green: 0.1, blue: 0.14))
        .cornerRadius(16)
    }

    // MARK: - Bandeja de Búsquedas Recientes
    private var recentSearchesTrayView: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "clock.arrow.circlepath")
                    .foregroundColor(.gray)
                    .font(.system(size: 12))
                Text("BÚSQUEDAS RECIENTES")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.gray)
                Spacer()
                Button("Borrar") {
                    clearRecentSearches()
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.pink)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(recentSearches) { item in
                        Button {
                            selectSavedAccount(item)
                        } label: {
                            HStack(spacing: 7) {
                                AsyncImage(url: api.proxyURL(for: item.profile_pic, filename: "\(item.username)_rec.jpg")) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Color.gray.opacity(0.2)
                                }
                                .frame(width: 26, height: 26)
                                .clipShape(Circle())

                                Text("@\(item.username)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.white)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.08))
                            .cornerRadius(18)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(red: 0.08, green: 0.08, blue: 0.12))
        .cornerRadius(16)
    }

    // MARK: - Conexión en Inicio: Historias Vistas y Descargadas
    private var homeStoryHistoryTrayView: some View {
        let all = api.storyHistory
        let dlCount = all.filter { $0.downloaded }.count
        let vwCount = all.filter { $0.viewed }.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundColor(.purple)
                        .font(.system(size: 12, weight: .bold))
                    Text("HISTORIAS VISTAS Y DESCARGADAS")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(red: 0.91, green: 0.84, blue: 1.0))
                }
                Spacer()
                Button {
                    activeStoryHistorySheet = StoryHistorySheetSession(filterUsername: nil, initialFilter: "all")
                } label: {
                    Text("Ver todas →")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.purple.opacity(0.28))
                        .clipShape(Capsule())
                }
            }

            HStack(spacing: 7) {
                homeHistoryFilterChip(title: "Todas (\(all.count))", color: .white, bg: Color.white.opacity(0.08), filter: "all")
                homeHistoryFilterChip(title: "📥 Descargadas (\(dlCount))", color: .green, bg: Color.green.opacity(0.15), filter: "downloaded")
                homeHistoryFilterChip(title: "👁️ Vistas (\(vwCount))", color: .purple, bg: Color.purple.opacity(0.18), filter: "viewed")
            }

            if all.isEmpty {
                Button {
                    activeStoryHistorySheet = StoryHistorySheetSession(filterUsername: nil, initialFilter: "all")
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: api.autoSaveViewedStories ? "tray.and.arrow.down.fill" : "clock")
                            .foregroundColor(api.autoSaveViewedStories ? .green : .gray)
                        Text(api.autoSaveViewedStories
                             ? "Modo guardado activo: al ver cualquier historia o destacada aparecerá aquí."
                             : "Toca aquí para ver el historial de historias.")
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.leading)
                        Spacer()
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.04))
                    .cornerRadius(10)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(Array(all.prefix(20))) { entry in
                            homeStoryHistoryCard(entry)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(red: 0.08, green: 0.08, blue: 0.13))
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.purple.opacity(0.28), lineWidth: 1)
        )
    }

    private func homeHistoryFilterChip(title: String, color: Color, bg: Color, filter: String) -> some View {
        Button {
            activeStoryHistorySheet = StoryHistorySheetSession(filterUsername: nil, initialFilter: filter)
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundColor(color)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(bg)
                .clipShape(Capsule())
        }
    }

    private func homeStoryHistoryCard(_ entry: StoryHistoryEntry) -> some View {
        let isHl = entry.source_type == "highlight" && !entry.highlight_title.isEmpty
        return Button {
            let storyItem = StoryItem(
                pk: nil,
                media_type: entry.media_type,
                url: entry.url,
                thumbnail: entry.thumbnail,
                taken_at: entry.taken_at,
                filename: entry.filename
            )
            let title = isHl ? "✨ \(entry.highlight_title) (@\(entry.username))" : "@\(entry.username) · Historia"
            activeStorySession = StoryViewerSession(
                items: [storyItem],
                initialIndex: 0,
                title: title,
                username: entry.username,
                profilePic: entry.profile_pic,
                sourceType: entry.source_type,
                highlightTitle: entry.highlight_title,
                highlightId: entry.highlight_id
            )
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    SmartThumbnailView(
                        rawURL: entry.thumbnail,
                        filename: entry.filename,
                        api: api,
                        contentMode: .fill
                    )
                    .frame(width: 92, height: 118)
                    .clipped()
                    .cornerRadius(10)

                    Text(entry.downloaded ? "📥" : "👁️")
                        .font(.system(size: 10))
                        .padding(4)
                        .background(Color.black.opacity(0.72))
                        .cornerRadius(6)
                        .padding(4)
                }

                Text("@\(entry.username)")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Text(isHl ? "✨ \(entry.highlight_title)" : "⭕ Activa")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(isHl ? .yellow : .pink)
                    .lineLimit(1)
            }
            .frame(width: 92)
        }
    }

    // MARK: - Search Results
    private var searchResultsList: some View {
        VStack(spacing: 0) {
            ForEach(searchResults) { u in
                Button {
                    selectAccount(u)
                } label: {
                    HStack(spacing: 12) {
                        AsyncImage(url: api.proxyURL(for: u.profile_pic_url, filename: "\(u.username).jpg")) { img in
                            img.resizable().scaledToFill()
                        } placeholder: {
                            Color.gray.opacity(0.3)
                        }
                        .frame(width: 44, height: 44)
                        .clipShape(Circle())
                        .overlay(
                            Circle().stroke(
                                u.has_stories ? Color.pink : Color.clear,
                                lineWidth: 2
                            )
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text("@\(u.username)")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(.white)
                                if u.is_verified {
                                    Image(systemName: "checkmark.seal.fill")
                                        .foregroundColor(.blue)
                                        .font(.system(size: 12))
                                }
                                if u.is_private {
                                    Image(systemName: "lock.fill")
                                        .foregroundColor(.gray)
                                        .font(.system(size: 11))
                                }
                            }
                            Text(u.full_name)
                                .font(.system(size: 12))
                                .foregroundColor(.gray)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("Ver Perfil →")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.pink)
                    }
                    .padding(12)
                }
                Divider().background(Color.white.opacity(0.08))
            }
        }
        .background(Color(red: 0.08, green: 0.08, blue: 0.12))
        .cornerRadius(16)
    }

    // MARK: - Profile Section
    private func profileExplorerSection(user: ProfileUser, prof: ResolveResponse) -> some View {
        let stories = prof.stories ?? []
        let highlights = prof.highlights ?? []
        let hasStories = !stories.isEmpty
        let currentAccount = SavedAccount(
            username: user.username,
            full_name: user.full_name,
            profile_pic: user.profile_pic_hd
        )
        let isFav = isFavorite(username: user.username)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                AsyncImage(url: api.proxyURL(for: user.profile_pic_hd, filename: "\(user.username)_hd.jpg")) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    ProgressView()
                }
                .frame(width: 78, height: 78)
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(
                        hasStories
                            ? LinearGradient(colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                            : LinearGradient(colors: [.gray.opacity(0.4)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 3
                    )
                )
                .onTapGesture {
                    if hasStories {
                        activeStorySession = StoryViewerSession(
                            items: stories,
                            initialIndex: 0,
                            title: "@\(user.username) · Historias",
                            username: user.username,
                            profilePic: user.profile_pic_hd,
                            sourceType: "story"
                        )
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text("@\(user.username)")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(.white)
                        if user.is_verified {
                            Image(systemName: "checkmark.seal.fill").foregroundColor(.blue)
                        }
                        if user.is_private {
                            Image(systemName: "lock.fill").foregroundColor(.orange)
                        }
                        Spacer()
                        Button {
                            Task { await handleResolve(userId: user.pk, forceRefresh: true) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white.opacity(0.85))
                                .padding(7)
                                .background(Color.white.opacity(0.1))
                                .clipShape(Circle())
                        }
                    }
                    Text(user.full_name)
                        .font(.system(size: 13))
                        .foregroundColor(.gray)

                    if user.media_count > 0 || user.follower_count > 0 || !api.isLoading {
                        HStack(spacing: 14) {
                            Text("**\(user.media_count)** posts").font(.system(size: 12))
                            Button {
                                guard !user.pk.isEmpty else { return }
                                activeFollowList = FollowListSession(
                                    userId: user.pk,
                                    username: user.username,
                                    followerCount: user.follower_count,
                                    followingCount: user.following_count,
                                    initialTab: "followers"
                                )
                            } label: {
                                Text("**\(user.follower_count)** seg.")
                                    .font(.system(size: 12))
                                    .underline(true, color: .white.opacity(0.35))
                            }
                            .buttonStyle(.plain)

                            Button {
                                guard !user.pk.isEmpty else { return }
                                activeFollowList = FollowListSession(
                                    userId: user.pk,
                                    username: user.username,
                                    followerCount: user.follower_count,
                                    followingCount: user.following_count,
                                    initialTab: "following"
                                )
                            } label: {
                                Text("**\(user.following_count)** sig.")
                                    .font(.system(size: 12))
                                    .underline(true, color: .white.opacity(0.35))
                            }
                            .buttonStyle(.plain)
                        }
                        .foregroundColor(.white.opacity(0.85))
                    }
                }
            }

            if api.isLoading && profilePosts.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().tint(.pink)
                    Text("Cargando historias y fotos de @\(user.username)...")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.pink)
                    Spacer()
                }
                .padding(10)
                .background(Color.pink.opacity(0.12))
                .cornerRadius(10)
            }

            if !user.biography.isEmpty {
                Text(user.biography)
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.85))
            }

            // Botón Favorito
            Button {
                toggleFavorite(account: currentAccount)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isFav ? "star.fill" : "star")
                        .foregroundColor(isFav ? .yellow : .white)
                    Text(isFav ? "En Favoritos" : "⭐ Añadir a Favoritos")
                        .font(.system(size: 13, weight: .bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(isFav ? Color.yellow.opacity(0.18) : Color.white.opacity(0.08))
                .foregroundColor(isFav ? .yellow : .white)
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(isFav ? Color.yellow.opacity(0.4) : Color.white.opacity(0.12), lineWidth: 1)
                )
            }

            HStack(spacing: 10) {
                Button {
                    if hasStories {
                        activeStorySession = StoryViewerSession(
                            items: stories,
                            initialIndex: 0,
                            title: "@\(user.username) · Historias",
                            username: user.username,
                            profilePic: user.profile_pic_hd,
                            sourceType: "story"
                        )
                    } else {
                        api.toastMessage = "Este usuario no tiene historias activas hoy."
                    }
                } label: {
                    Text(hasStories ? "🕵️‍♂️ Ver Historias (\(stories.count))" : "Sin Historias Hoy")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(hasStories ? Color.pink.opacity(0.22) : Color.white.opacity(0.08))
                        .foregroundColor(hasStories ? .pink : .gray)
                        .cornerRadius(12)
                }

                Button {
                    let picItem = StoryItem(
                        pk: user.pk,
                        media_type: "photo",
                        url: user.profile_pic_hd,
                        thumbnail: user.profile_pic_hd,
                        taken_at: nil,
                        filename: "\(user.username)_profile_hd.jpg"
                    )
                    Task { await api.saveMediaToPhotos(item: picItem) }
                } label: {
                    Text("🖼️ Guardar Foto HD")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.white.opacity(0.1))
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
            }

            if !user.pk.isEmpty {
                HStack(spacing: 10) {
                    Button {
                        activeFollowList = FollowListSession(
                            userId: user.pk,
                            username: user.username,
                            followerCount: user.follower_count,
                            followingCount: user.following_count,
                            initialTab: "followers"
                        )
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "person.2.fill")
                                .font(.system(size: 12))
                            Text("Seguidores (\(user.follower_count))")
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.08))
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }

                    Button {
                        activeFollowList = FollowListSession(
                            userId: user.pk,
                            username: user.username,
                            followerCount: user.follower_count,
                            followingCount: user.following_count,
                            initialTab: "following"
                        )
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "person.badge.plus.fill")
                                .font(.system(size: 12))
                            Text("Seguidos (\(user.following_count))")
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.08))
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }
                }
            }

            // Botón de Historial de Historias vistas y descargadas de esta cuenta
            let accHistoryCount = api.storyHistoryForAccount(user.username).count
            Button {
                activeStoryHistorySheet = StoryHistorySheetSession(filterUsername: user.username)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 13, weight: .bold))
                    Text("Historias vistas y descargadas (\(accHistoryCount))")
                        .font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.purple.opacity(0.16))
                .foregroundColor(Color(red: 0.91, green: 0.84, blue: 1.0))
                .cornerRadius(12)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.purple.opacity(0.42), lineWidth: 1)
                )
            }

            // Bandeja de Destacadas
            if !highlights.isEmpty {
                Text("✨ HISTORIAS DESTACADAS (\(highlights.count))")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.gray)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(highlights) { hl in
                            Button {
                                Task { await openHighlightExplorer(hl) }
                            } label: {
                                VStack(spacing: 5) {
                                    SmartThumbnailView(
                                        rawURL: hl.cover_url,
                                        filename: "hl_\(hl.pk).jpg",
                                        api: api
                                    )
                                    .frame(width: 60, height: 60)
                                    .clipShape(Circle())
                                    .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 2))

                                    Text(hl.title)
                                        .font(.system(size: 11))
                                        .foregroundColor(.white)
                                        .frame(width: 64)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }

            // Grid de Publicaciones con Skeleton Loading
            if profilePosts.isEmpty && api.isLoading {
                VStack(alignment: .leading, spacing: 8) {
                    Text("CARGANDO PUBLICACIONES...")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.gray)

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(0..<6, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.white.opacity(0.06))
                                .frame(height: 115)
                                .overlay(
                                    ProgressView()
                                        .scaleEffect(0.8)
                                        .tint(.white.opacity(0.3))
                                )
                        }
                    }
                }
            } else if !profilePosts.isEmpty {
                Text("PUBLICACIONES (\(profilePosts.count))")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.gray)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                    ForEach(profilePosts) { p in
                        Button {
                            selectedPost = p
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                AsyncImage(url: api.proxyURL(for: p.thumbnail, filename: "\(p.code).jpg")) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Color.gray.opacity(0.2)
                                }
                                .frame(height: 115)
                                .clipped()

                                if p.items.count > 1 {
                                    Image(systemName: "square.fill.on.square.fill")
                                        .font(.system(size: 11))
                                        .foregroundColor(.white)
                                        .padding(5)
                                        .background(Color.black.opacity(0.6))
                                        .clipShape(Circle())
                                        .padding(4)
                                } else if p.media_type == "video" {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 11))
                                        .foregroundColor(.white)
                                        .padding(5)
                                        .background(Color.black.opacity(0.6))
                                        .clipShape(Circle())
                                        .padding(4)
                                }
                            }
                        }
                    }
                }

                if !nextCursor.isEmpty {
                    Button {
                        Task { await loadMorePosts(user: user) }
                    } label: {
                        Text("➕ Cargar más publicaciones")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.08))
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(red: 0.1, green: 0.1, blue: 0.14))
        .cornerRadius(20)
    }

    // MARK: - Direct Media Section
    private var directMediaListSection: some View {
        VStack(spacing: 14) {
            ForEach(Array(directItems.enumerated()), id: \.element.id) { index, item in
                VStack(spacing: 10) {
                    ZStack {
                        SmartThumbnailView(
                            rawURL: item.thumbnail ?? item.url,
                            filename: "thumb_" + item.filename,
                            api: api,
                            contentMode: .fit
                        )
                        .frame(maxHeight: 360)
                        .cornerRadius(12)

                        if item.media_type == "video" {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 48))
                                .foregroundColor(.white.opacity(0.9))
                                .shadow(radius: 8)
                        }
                    }
                    .onTapGesture {
                        activeStorySession = StoryViewerSession(
                            items: directItems,
                            initialIndex: index,
                            title: "Vista Previa"
                        )
                    }

                    Button {
                        Task { await api.saveMediaToPhotos(item: item) }
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.down.fill")
                            Text("Guardar en Fotos")
                        }
                        .font(.system(size: 15, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.pink)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }
                }
                .padding(14)
                .background(Color(red: 0.1, green: 0.1, blue: 0.14))
                .cornerRadius(18)
            }
        }
    }

    // MARK: - Actions
    private func selectAccount(_ u: SearchUser) {
        searchText = "@\(u.username)"
        searchResults = []

        // 1. Acceso instantáneo por caché en memoria (si tiene contenido)
        if let cached = api.getCachedProfile(for: "@\(u.username)"),
           (cached.posts?.isEmpty == false || cached.highlights?.isEmpty == false) {
            resolvedProfile = cached
            profilePosts = cached.posts ?? []
            nextCursor = cached.next_cursor ?? ""
            directItems = []
            return
        }

        // 2. Optimistic UI: Mostrar perfil preliminar de inmediato
        let placeholder = ProfileUser(
            pk: u.pk,
            username: u.username,
            full_name: u.full_name,
            biography: "",
            profile_pic_hd: u.profile_pic_url,
            is_private: u.is_private,
            is_verified: u.is_verified,
            media_count: 0,
            follower_count: 0,
            following_count: 0
        )
        resolvedProfile = ResolveResponse(
            status: "ok",
            type: "profile",
            user: placeholder,
            stories: [],
            highlights: [],
            posts: [],
            next_cursor: nil,
            username: u.username,
            count: 0,
            items: []
        )
        profilePosts = []
        directItems = []

        Task {
            await handleResolve(userId: u.pk)
        }
    }

    private func selectSavedAccount(_ account: SavedAccount) {
        searchText = "@\(account.username)"
        searchResults = []

        if let cached = api.getCachedProfile(for: "@\(account.username)"),
           (cached.posts?.isEmpty == false || cached.highlights?.isEmpty == false) {
            resolvedProfile = cached
            profilePosts = cached.posts ?? []
            nextCursor = cached.next_cursor ?? ""
            directItems = []
            return
        }

        let placeholder = ProfileUser(
            pk: "",
            username: account.username,
            full_name: account.full_name,
            biography: "",
            profile_pic_hd: account.profile_pic,
            is_private: false,
            is_verified: false,
            media_count: 0,
            follower_count: 0,
            following_count: 0
        )
        resolvedProfile = ResolveResponse(
            status: "ok",
            type: "profile",
            user: placeholder,
            stories: [],
            highlights: [],
            posts: [],
            next_cursor: nil,
            username: account.username,
            count: 0,
            items: []
        )
        profilePosts = []
        directItems = []

        Task {
            await handleResolve()
        }
    }

    private func runAccountSearch() async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }
        do {
            searchResults = try await api.searchAccounts(query: q)
        } catch {
            api.errorMessage = error.localizedDescription
        }
    }

    private func handleResolve(userId: String? = nil, forceRefresh: Bool = false) async {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        searchResults = []
        api.isLoading = true
        defer { api.isLoading = false }

        do {
            let res = try await api.resolve(input: q, userId: userId, forceRefresh: forceRefresh)
            if res.type == "profile" {
                resolvedProfile = res
                profilePosts = res.posts ?? []
                nextCursor = res.next_cursor ?? ""
                directItems = []

                if let u = res.user {
                    addRecentSearch(account: SavedAccount(
                        username: u.username,
                        full_name: u.full_name,
                        profile_pic: u.profile_pic_hd
                    ))
                }
            } else {
                resolvedProfile = nil
                let items = res.items ?? []
                directItems = items
                if (res.type == "story" || res.type == "user_stories" || res.type == "highlight"), !items.isEmpty {
                    let uname = res.username ?? "instagram"
                    activeStorySession = StoryViewerSession(
                        items: items,
                        initialIndex: 0,
                        title: "@\(uname) · Historias",
                        username: uname,
                        sourceType: res.type == "highlight" ? "highlight" : "story",
                        highlightTitle: res.type == "highlight" ? "Destacada" : ""
                    )
                }
            }
        } catch {
            api.errorMessage = error.localizedDescription
        }
    }

    private func openHighlightExplorer(_ hl: HighlightTrayItem) async {
        api.isLoading = true
        defer { api.isLoading = false }
        do {
            let detail = try await api.fetchHighlight(pk: hl.pk)
            if detail.items.isEmpty {
                api.toastMessage = "Esta destacada no tiene historias activas."
                return
            }
            activeHighlightDetail = detail
        } catch {
            api.errorMessage = error.localizedDescription
        }
    }

    private func loadMorePosts(user: ProfileUser) async {
        guard !nextCursor.isEmpty else { return }
        do {
            let more = try await api.fetchMorePosts(userId: user.pk, username: user.username, cursor: nextCursor)
            profilePosts.append(contentsOf: more.posts)
            nextCursor = more.next_cursor
        } catch {
            api.errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Miniatura Inteligente con Caché Local (CDN Directo + Respaldo Proxy)
struct SmartThumbnailView: View {
    let rawURL: String
    let filename: String
    @ObservedObject var api: APIClient
    var contentMode: ContentMode = .fill

    @State private var uiImage: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let img = uiImage {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else if failed {
                Color.white.opacity(0.08)
                    .overlay(
                        Image(systemName: "photo")
                            .foregroundColor(.gray)
                    )
            } else {
                Color.white.opacity(0.08)
                    .overlay(ProgressView().tint(.white.opacity(0.7)))
            }
        }
        .task(id: rawURL) {
            guard uiImage == nil else { return }
            failed = false
            if let localURL = try? await api.downloadMediaToCache(rawURL: rawURL, filename: filename, expectVideo: false),
               let decoded = UIImage(contentsOfFile: localURL.path) {
                uiImage = decoded
            } else if !Task.isCancelled {
                failed = true
            }
        }
    }
}

// MARK: - Banner Flotante de Avisos dentro de Modales
struct ModalFeedbackBanner: View {
    @ObservedObject var api: APIClient

    var body: some View {
        if let msg = api.toastMessage ?? api.errorMessage {
            let isError = (api.toastMessage == nil && api.errorMessage != nil)
            Text(msg)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    Capsule()
                        .fill(isError ? Color.red.opacity(0.9) : Color.black.opacity(0.85))
                )
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.18), lineWidth: 1)
                )
                .padding(.horizontal, 20)
                .onTapGesture {
                    api.toastMessage = nil
                    api.errorMessage = nil
                }
                .task(id: msg) {
                    try? await Task.sleep(nanoseconds: 2_600_000_000)
                    if !Task.isCancelled {
                        api.toastMessage = nil
                        api.errorMessage = nil
                    }
                }
        }
    }
}

// MARK: - Explorador de Destacadas (Ver en Fila / Modo Historias / Selección Múltiple)
struct HighlightExplorerSheetView: View {
    let highlight: HighlightDetailResponse
    @ObservedObject var api: APIClient
    @Environment(\.dismiss) private var dismiss

    @State private var selectedIndices: Set<Int> = []
    @State private var isDownloadingBatch = false
    @State private var innerStorySession: StoryViewerSession?

    var body: some View {
        NavigationStack {
            ZStack {
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        Button {
                            guard !highlight.items.isEmpty else { return }
                            innerStorySession = StoryViewerSession(
                                items: highlight.items,
                                initialIndex: 0,
                                title: "✨ \(highlight.title)",
                                username: highlight.username,
                                sourceType: "highlight",
                                highlightTitle: highlight.title,
                                highlightId: highlight.pk
                            )
                        } label: {
                            HStack {
                                Image(systemName: "play.circle.fill")
                                Text("Ver una por una")
                            }
                            .font(.system(size: 13, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.pink.opacity(0.2))
                            .foregroundColor(.pink)
                            .cornerRadius(10)
                        }

                        Button {
                            if selectedIndices.count == highlight.items.count {
                                selectedIndices.removeAll()
                            } else {
                                selectedIndices = Set(highlight.items.indices)
                            }
                        } label: {
                            Text(selectedIndices.count == highlight.items.count ? "Deseleccionar" : "Seleccionar todas")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.1))
                                .foregroundColor(.white)
                                .cornerRadius(10)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)

                    HStack {
                        Text("\(selectedIndices.count) de \(highlight.items.count) seleccionadas")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white)
                        Spacer()
                        Button {
                            Task { await downloadSelectedItems() }
                        } label: {
                            HStack {
                                if isDownloadingBatch { ProgressView().tint(.white) }
                                Text(selectedIndices.isEmpty ? "Guardar selección" : "⬇️ Guardar (\(selectedIndices.count))")
                                    .font(.system(size: 13, weight: .bold))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(selectedIndices.isEmpty ? Color.gray.opacity(0.3) : Color.pink)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                        }
                        .disabled(selectedIndices.isEmpty || isDownloadingBatch)
                    }
                    .padding(.horizontal, 16)

                    // Cuadrícula 2 columnas de historias
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(highlight.items.indices, id: \.self) { idx in
                                let item = highlight.items[idx]
                                let isSelected = selectedIndices.contains(idx)

                                VStack(spacing: 0) {
                                    ZStack(alignment: .topTrailing) {
                                        SmartThumbnailView(
                                            rawURL: item.thumbnail ?? item.url,
                                            filename: "thumb_" + item.filename,
                                            api: api,
                                            contentMode: .fill
                                        )
                                        .frame(height: 190)
                                        .clipped()
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            innerStorySession = StoryViewerSession(
                                                items: highlight.items,
                                                initialIndex: idx,
                                                title: "✨ \(highlight.title)",
                                                username: highlight.username,
                                                sourceType: "highlight",
                                                highlightTitle: highlight.title,
                                                highlightId: highlight.pk
                                            )
                                        }

                                        // Casilla de verificación
                                        Button {
                                            if isSelected {
                                                selectedIndices.remove(idx)
                                            } else {
                                                selectedIndices.insert(idx)
                                            }
                                        } label: {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 6)
                                                    .fill(isSelected ? Color.pink : Color.black.opacity(0.6))
                                                    .frame(width: 26, height: 26)
                                                if isSelected {
                                                    Image(systemName: "checkmark")
                                                        .font(.system(size: 14, weight: .bold))
                                                        .foregroundColor(.white)
                                                }
                                            }
                                            .padding(8)
                                        }
                                    }

                                    HStack {
                                        Text(item.media_type == "video" ? "▶ Video" : "📷 Foto")
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundColor(.gray)
                                        if let match = api.storyMatchStatus(for: item, username: highlight.username) {
                                            Text(match.downloaded ? "📥" : "👁️")
                                                .font(.system(size: 10, weight: .bold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(match.downloaded ? Color.green.opacity(0.22) : Color.purple.opacity(0.24))
                                                .cornerRadius(5)
                                        }
                                        Spacer()
                                        Button {
                                            api.recordStoryHistory(
                                                item: item,
                                                username: highlight.username,
                                                sourceType: "highlight",
                                                highlightTitle: highlight.title,
                                                highlightId: highlight.pk,
                                                action: "downloaded"
                                            )
                                            Task { await api.saveMediaToPhotos(item: item) }
                                        } label: {
                                            Image(systemName: "square.and.arrow.down")
                                                .font(.system(size: 13, weight: .bold))
                                                .foregroundColor(.pink)
                                        }
                                    }
                                    .padding(8)
                                    .background(Color(red: 0.1, green: 0.1, blue: 0.14))
                                }
                                .cornerRadius(12)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(isSelected ? Color.pink : Color.white.opacity(0.1), lineWidth: isSelected ? 2 : 1)
                                )
                            }
                        }
                        .padding(16)
                    }
                }
                .background(Color(red: 0.05, green: 0.05, blue: 0.08))

                // Visor integrado sin presentar un segundo UIViewController modal encima del sheet
                if let session = innerStorySession {
                    AnonymousStoryPlayerView(
                        session: session,
                        api: api,
                        onClose: { innerStorySession = nil }
                    )
                    .transition(.opacity)
                    .zIndex(10)
                }

                if innerStorySession == nil {
                    VStack {
                        Spacer()
                        ModalFeedbackBanner(api: api)
                            .padding(.bottom, 16)
                    }
                    .zIndex(15)
                }
            }
            .navigationTitle("✨ \(highlight.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(innerStorySession == nil ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
    }

    private func downloadSelectedItems() async {
        isDownloadingBatch = true
        defer { isDownloadingBatch = false }
        for idx in selectedIndices {
            let item = highlight.items[idx]
            api.recordStoryHistory(
                item: item,
                username: highlight.username,
                sourceType: "highlight",
                highlightTitle: highlight.title,
                highlightId: highlight.pk,
                action: "downloaded"
            )
            await api.saveMediaToPhotos(item: item)
        }
        api.toastMessage = "✅ Se guardaron \(selectedIndices.count) historia(s) en Fotos."
    }
}

// MARK: - Capa Ligera Nativa AVPlayerLayer (Sin AVPlayerViewController ni Pantalla Negra)
final class PlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct StoryAVPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.backgroundColor = .clear
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

// MARK: - Renderizador Inteligente de Foto/Video para Historias y Destacadas
struct SmartStoryMediaView: View {
    let item: StoryItem
    @ObservedObject var api: APIClient
    let onTapPrev: () -> Void
    let onTapNext: () -> Void

    @State private var loadedImage: UIImage?
    @State private var player: AVPlayer?
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var isMuted = false
    @State private var reloadID = UUID()
    @State private var endObserver: NSObjectProtocol?

    var body: some View {
        ZStack {
            // Vista previa o foto cargada
            if let img = loadedImage, (item.media_type != "video" || player == nil) {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .opacity(item.media_type == "video" ? 0.65 : 1.0)
            }

            // Reproductor nativo desde archivo .mp4 local en caché
            if item.media_type == "video", let p = player {
                StoryAVPlayerLayerView(player: p)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // Zonas táctiles izquierda (anterior) y derecha (siguiente)
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: geo.size.width * 0.35)
                        .contentShape(Rectangle())
                        .onTapGesture { onTapPrev() }
                    Color.clear
                        .frame(width: geo.size.width * 0.65)
                        .contentShape(Rectangle())
                        .onTapGesture { onTapNext() }
                }
            }

            // Indicador de carga real
            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.3)
                    Text("Cargando historia...")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                }
                .padding(18)
                .background(Color.black.opacity(0.65))
                .cornerRadius(14)
            }

            // Mensaje de error con botón Reintentar (encima de las zonas táctiles)
            if let err = loadError, !isLoading {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 36))
                        .foregroundColor(.orange)
                    Text(err)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button {
                        reloadID = UUID()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                            Text("Reintentar")
                        }
                        .font(.system(size: 14, weight: .bold))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Color.pink)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                    }
                }
                .padding(20)
                .background(Color.black.opacity(0.75))
                .cornerRadius(16)
            }

            // Botón de sonido encima de las zonas táctiles para que siempre responda
            if item.media_type == "video", player != nil {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            isMuted.toggle()
                            player?.isMuted = isMuted
                        } label: {
                            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.white)
                                .padding(11)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Circle())
                        }
                        .padding(16)
                    }
                }
            }
        }
        .task(id: "\(item.id)_\(reloadID.uuidString)") {
            cleanupPlayer()
            loadedImage = nil
            loadError = nil
            isLoading = true

            if item.media_type == "video" {
                if let thumb = item.thumbnail, !thumb.isEmpty, thumb != item.url {
                    if let thumbFile = try? await api.downloadMediaToCache(rawURL: thumb, filename: "thumb_" + item.filename, expectVideo: false),
                       let thumbImg = UIImage(contentsOfFile: thumbFile.path),
                       !Task.isCancelled {
                        self.loadedImage = thumbImg
                    }
                }

                do {
                    let localVideoURL = try await api.downloadMediaToCache(
                        rawURL: item.url,
                        filename: item.filename,
                        expectVideo: true
                    )
                    guard !Task.isCancelled else { return }

                    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
                    try? AVAudioSession.sharedInstance().setActive(true)

                    let playerItem = AVPlayerItem(url: localVideoURL)
                    let avPlayer = AVPlayer(playerItem: playerItem)
                    avPlayer.isMuted = isMuted
                    avPlayer.actionAtItemEnd = .none

                    let observer = NotificationCenter.default.addObserver(
                        forName: .AVPlayerItemDidPlayToEndTime,
                        object: playerItem,
                        queue: .main
                    ) { _ in
                        avPlayer.seek(to: .zero)
                        avPlayer.play()
                    }
                    self.endObserver = observer
                    self.player = avPlayer
                    self.isLoading = false
                    avPlayer.play()
                } catch {
                    guard !Task.isCancelled else { return }
                    self.isLoading = false
                    self.loadError = "No se pudo cargar este video. Toca Reintentar."
                }
            } else {
                do {
                    let localImgURL = try await api.downloadMediaToCache(
                        rawURL: item.url,
                        filename: item.filename,
                        expectVideo: false
                    )
                    guard !Task.isCancelled else { return }
                    if let uiImg = UIImage(contentsOfFile: localImgURL.path) {
                        self.loadedImage = uiImg
                        self.isLoading = false
                    } else {
                        self.isLoading = false
                        self.loadError = "No se pudo decodificar la imagen."
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.isLoading = false
                    self.loadError = "No se pudo cargar esta historia. Toca Reintentar."
                }
            }
        }
        .onDisappear {
            cleanupPlayer()
        }
    }

    private func cleanupPlayer() {
        player?.pause()
        player = nil
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
    }
}

// MARK: - Visor Anónimo de Historias (Una por una a pantalla completa, siempre cerrable)
struct AnonymousStoryPlayerView: View {
    let session: StoryViewerSession
    @ObservedObject var api: APIClient
    let onClose: () -> Void

    @State private var currentIndex: Int
    @State private var isSavingCurrent = false

    init(session: StoryViewerSession, api: APIClient, onClose: @escaping () -> Void) {
        self.session = session
        self._api = ObservedObject(wrappedValue: api)
        self.onClose = onClose
        let validIndex = session.items.indices.contains(session.initialIndex) ? session.initialIndex : 0
        _currentIndex = State(initialValue: validIndex)
    }

    var body: some View {
        let items = session.items
        let hasCurrent = items.indices.contains(currentIndex)

        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 12) {
                // Barras de progreso (siempre visibles arriba)
                if !items.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(items.indices, id: \.self) { idx in
                            Rectangle()
                                .fill(idx <= currentIndex ? Color.pink : Color.white.opacity(0.25))
                                .frame(height: 3)
                                .cornerRadius(2)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                }

                // Encabezado con botón Cerrar SIEMPRE presente (imposible quedar atrapado)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hasCurrent ? "\(session.title) (\(currentIndex + 1)/\(items.count))" : session.title)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text(playerSubtitle(hasCurrent: hasCurrent, item: hasCurrent ? items[currentIndex] : nil))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.green)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        api.setAutoSaveViewedStories(!api.autoSaveViewedStories)
                        if api.autoSaveViewedStories && hasCurrent {
                            recordCurrentViewed(items[currentIndex])
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: api.autoSaveViewedStories ? "tray.and.arrow.down.fill" : "tray")
                                .font(.system(size: 11, weight: .bold))
                            Text(api.autoSaveViewedStories ? "Auto" : "Off")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(api.autoSaveViewedStories ? Color.green.opacity(0.24) : Color.white.opacity(0.14))
                        .foregroundColor(api.autoSaveViewedStories ? .green : .white.opacity(0.75))
                        .overlay(
                            Capsule().stroke(api.autoSaveViewedStories ? Color.green.opacity(0.6) : Color.white.opacity(0.2), lineWidth: 1)
                        )
                        .clipShape(Capsule())
                    }
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 30))
                            .foregroundColor(.white.opacity(0.9))
                    }
                }
                .padding(.horizontal, 16)

                Spacer(minLength: 4)

                if hasCurrent {
                    let current = items[currentIndex]

                    SmartStoryMediaView(
                        item: current,
                        api: api,
                        onTapPrev: {
                            if currentIndex > 0 {
                                currentIndex -= 1
                            }
                        },
                        onTapNext: {
                            if currentIndex < items.count - 1 {
                                currentIndex += 1
                            } else {
                                onClose()
                            }
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Spacer(minLength: 4)

                    Button {
                        guard !isSavingCurrent else { return }
                        isSavingCurrent = true
                        api.recordStoryHistory(
                            item: current,
                            username: resolvedSessionUsername(),
                            profilePic: session.profilePic,
                            sourceType: session.sourceType,
                            highlightTitle: session.highlightTitle,
                            highlightId: session.highlightId,
                            action: "downloaded"
                        )
                        Task {
                            await api.saveMediaToPhotos(item: current)
                            isSavingCurrent = false
                        }
                    } label: {
                        HStack {
                            if isSavingCurrent {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "square.and.arrow.down.fill")
                            }
                            Text(isSavingCurrent ? "Guardando..." : "Guardar en Fotos")
                        }
                        .font(.system(size: 16, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(LinearGradient(colors: [.orange, .pink, .purple], startPoint: .leading, endPoint: .trailing))
                        .foregroundColor(.white)
                        .cornerRadius(14)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    }
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.circle")
                            .font(.system(size: 40))
                            .foregroundColor(.gray)
                        Text("No hay historias disponibles para mostrar.")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundColor(.white.opacity(0.85))
                        Button("Cerrar", action: onClose)
                            .font(.system(size: 15, weight: .bold))
                            .padding(.horizontal, 24)
                            .padding(.vertical, 10)
                            .background(Color.pink)
                            .foregroundColor(.white)
                            .cornerRadius(10)
                    }
                    Spacer()
                }
            }

            VStack {
                ModalFeedbackBanner(api: api)
                    .padding(.top, 58)
                Spacer()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 40, coordinateSpace: .local)
                .onEnded { value in
                    if value.translation.height > 90 && abs(value.translation.height) > abs(value.translation.width) {
                        onClose()
                    }
                }
        )
        .onAppear {
            if api.autoSaveViewedStories, session.items.indices.contains(currentIndex) {
                recordCurrentViewed(session.items[currentIndex])
            }
        }
        .onChange(of: currentIndex) { newIdx in
            if api.autoSaveViewedStories, session.items.indices.contains(newIdx) {
                recordCurrentViewed(session.items[newIdx])
            }
        }
    }

    private func resolvedSessionUsername() -> String {
        if !session.username.isEmpty { return session.username }
        let cleaned = session.title
            .replacingOccurrences(of: "@", with: "")
            .components(separatedBy: " ")
            .first ?? "usuario"
        return cleaned.isEmpty ? "usuario" : cleaned
    }

    private func recordCurrentViewed(_ item: StoryItem) {
        api.recordStoryHistory(
            item: item,
            username: resolvedSessionUsername(),
            profilePic: session.profilePic,
            sourceType: session.sourceType,
            highlightTitle: session.highlightTitle,
            highlightId: session.highlightId,
            action: "viewed"
        )
    }

    private func playerSubtitle(hasCurrent: Bool, item: StoryItem?) -> String {
        var parts = ["🕵️‍♂️ Anónimo"]
        if session.sourceType == "highlight", !session.highlightTitle.isEmpty {
            parts.append("✨ \(session.highlightTitle)")
        }
        if let taken = item?.taken_at, !taken.isEmpty {
            parts.append(taken)
        }
        if api.autoSaveViewedStories {
            parts.append("💾 Guardada")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Hoja Detalle de Publicación (Con Selección Múltiple)
struct PostDetailSheetView: View {
    let post: PostItem
    let username: String
    @ObservedObject var api: APIClient
    @Environment(\.dismiss) private var dismiss

    @State private var selectedIndices: Set<Int> = []
    @State private var isDownloading = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack {
                    Button {
                        if selectedIndices.count == post.items.count {
                            selectedIndices.removeAll()
                        } else {
                            selectedIndices = Set(post.items.indices)
                        }
                    } label: {
                        Text(selectedIndices.count == post.items.count ? "Deseleccionar" : "Seleccionar todas")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.pink)
                    }

                    Spacer()

                    Button {
                        Task { await downloadSelected() }
                    } label: {
                        HStack {
                            if isDownloading { ProgressView().tint(.white) }
                            Text(selectedIndices.isEmpty ? "Guardar selección" : "⬇️ Guardar (\(selectedIndices.count))")
                                .font(.system(size: 13, weight: .bold))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(selectedIndices.isEmpty ? Color.gray.opacity(0.3) : Color.pink)
                        .foregroundColor(.white)
                        .cornerRadius(8)
                    }
                    .disabled(selectedIndices.isEmpty || isDownloading)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)

                ScrollView {
                    VStack(spacing: 16) {
                        ForEach(post.items.indices, id: \.self) { idx in
                            let item = post.items[idx]
                            let isSelected = selectedIndices.contains(idx)

                            VStack(spacing: 10) {
                                HStack {
                                    Text("Elemento #\(idx + 1) (\(item.media_type.uppercased()))")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(.white)
                                    Spacer()
                                    Button {
                                        if isSelected { selectedIndices.remove(idx) }
                                        else { selectedIndices.insert(idx) }
                                    } label: {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 6)
                                                .fill(isSelected ? Color.pink : Color.white.opacity(0.1))
                                                .frame(width: 24, height: 24)
                                            if isSelected {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 12, weight: .bold))
                                                    .foregroundColor(.white)
                                            }
                                        }
                                    }
                                }

                                AsyncImage(url: api.proxyURL(for: item.thumbnail ?? item.url, filename: item.filename)) { img in
                                    img.resizable().scaledToFit()
                                } placeholder: {
                                    ProgressView().frame(height: 220)
                                }
                                .cornerRadius(12)

                                Button {
                                    Task { await api.saveMediaToPhotos(item: item) }
                                } label: {
                                    HStack {
                                        Image(systemName: "square.and.arrow.down.fill")
                                        Text("Guardar este archivo en Fotos")
                                    }
                                    .font(.system(size: 14, weight: .bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color.white.opacity(0.1))
                                    .foregroundColor(.white)
                                    .cornerRadius(12)
                                }
                            }
                            .padding(12)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(16)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16)
                                    .stroke(isSelected ? Color.pink : Color.clear, lineWidth: 2)
                            )
                        }
                    }
                    .padding(16)
                }
            }
            .background(Color(red: 0.05, green: 0.05, blue: 0.08))
            .navigationTitle("@\(username) · \(post.items.count) archivo(s)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
            .onAppear {
                selectedIndices = Set(post.items.indices)
            }
        }
    }

    private func downloadSelected() async {
        isDownloading = true
        defer { isDownloading = false }
        for idx in selectedIndices {
            let item = post.items[idx]
            await api.saveMediaToPhotos(item: item)
        }
        api.toastMessage = "✅ Se guardaron \(selectedIndices.count) archivo(s) en Fotos."
    }
}

// MARK: - Instagram Web View Representable
struct InstagramWebView: UIViewRepresentable {
    let url: URL
    @Binding var isLoading: Bool
    var onSessionCaptured: ((String) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = WKWebsiteDataStore.default()

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true

        // Observar almacenamiento de cookies de WebKit
        let cookieStore = configuration.websiteDataStore.httpCookieStore
        cookieStore.getAllCookies { cookies in
            let existingSid = cookies.first(where: {
                $0.domain.lowercased().contains("instagram.com") &&
                $0.name.lowercased() == "sessionid" &&
                !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                $0.value != "\"\""
            })?.value.trimmingCharacters(in: .whitespacesAndNewlines)
            context.coordinator.initialSessionId = existingSid
            cookieStore.add(context.coordinator)
            DispatchQueue.main.async {
                let request = URLRequest(url: url)
                webView.load(request)
            }
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.websiteDataStore.httpCookieStore.remove(coordinator)
    }

    static func clearWebCookies(completion: (() -> Void)? = nil) {
        Task { @MainActor in
            InstagramLocalWebBridge.shared.reset()
        }
        let dataStore = WKWebsiteDataStore.default()
        let cookieStore = dataStore.httpCookieStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()

        cookieStore.getAllCookies { cookies in
            let group = DispatchGroup()
            for cookie in cookies {
                let domain = cookie.domain.lowercased()
                if domain.contains("instagram") || domain.contains("facebook") || domain.contains("meta") {
                    group.enter()
                    cookieStore.delete(cookie) {
                        group.leave()
                    }
                }
            }
            group.notify(queue: .main) {
                dataStore.fetchDataRecords(ofTypes: types) { records in
                    let igRecords = records.filter { record in
                        let name = record.displayName.lowercased()
                        return name.contains("instagram") || name.contains("facebook") || name.contains("meta")
                    }
                    if !igRecords.isEmpty {
                        dataStore.removeData(ofTypes: types, for: igRecords) {
                            DispatchQueue.main.async { completion?() }
                        }
                    } else {
                        DispatchQueue.main.async { completion?() }
                    }
                }
            }
        }
    }

    static func readCurrentSessionFromWebStore(completion: @escaping (String?) -> Void) {
        let cookieStore = WKWebsiteDataStore.default().httpCookieStore
        cookieStore.getAllCookies { cookies in
            var foundSessionId: String? = nil
            for cookie in cookies {
                let domain = cookie.domain.lowercased()
                guard domain.contains("instagram.com") else { continue }
                let name = cookie.name.lowercased()
                let val = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
                if name == "sessionid" && val.count > 10 && val != "\"\"" {
                    foundSessionId = val
                    break
                }
            }
            DispatchQueue.main.async {
                if let sid = foundSessionId {
                    APIClient.saveInstagramWebCookies(cookies)
                    completion(sid)
                } else {
                    completion(nil)
                }
            }
        }
    }

    class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
        var parent: InstagramWebView
        var captured = false
        var initialSessionId: String? = nil
        var hasSeenLoginPage = false
        weak var currentWebView: WKWebView?

        init(_ parent: InstagramWebView) {
            self.parent = parent
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            currentWebView = webView
            DispatchQueue.main.async {
                self.parent.isLoading = true
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            currentWebView = webView
            let path = webView.url?.path.lowercased() ?? ""
            if path.contains("/accounts/login") || path.contains("/challenge") {
                hasSeenLoginPage = true
            }
            DispatchQueue.main.async {
                self.parent.isLoading = false
            }
            let store = webView.configuration.websiteDataStore.httpCookieStore
            checkCookies(in: store, currentURL: webView.url)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self, weak webView] in
                guard let self = self, let wv = webView else { return }
                self.checkCookies(in: wv.configuration.websiteDataStore.httpCookieStore, currentURL: wv.url)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let scheme = navigationAction.request.url?.scheme?.lowercased(),
               scheme != "http" && scheme != "https" && scheme != "about" && scheme != "blob" && scheme != "data" {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
            }
            return nil
        }

        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            checkCookies(in: cookieStore, currentURL: currentWebView?.url)
        }

        private func checkCookies(in cookieStore: WKHTTPCookieStore, currentURL: URL?) {
            guard !captured else { return }
            cookieStore.getAllCookies { [weak self] cookies in
                guard let self = self, !self.captured else { return }
                var foundSessionId: String? = nil
                var foundUserId: String? = nil

                for cookie in cookies {
                    let domain = cookie.domain.lowercased()
                    guard domain.contains("instagram.com") else { continue }
                    let name = cookie.name.lowercased()
                    let val = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if name == "sessionid" && !val.isEmpty && val != "\"\"" {
                        foundSessionId = val
                    } else if name == "ds_user_id" && !val.isEmpty && val != "\"\"" {
                        foundUserId = val
                    }
                }

                guard let sid = foundSessionId, sid.count > 10,
                      (foundUserId != nil || sid.contains("%3A") || sid.contains(":")) else {
                    return
                }

                // Evitar auto-capturar una cookie vieja/expirada que ya estaba antes de iniciar sesión
                let isNewSession = (self.initialSessionId == nil || sid != self.initialSessionId)
                let currentPath = currentURL?.path.lowercased() ?? ""
                let isOnLoginOrChallenge = currentPath.contains("/accounts/login") || currentPath.contains("/challenge")
                let finishedAfterLogin = self.hasSeenLoginPage && !isOnLoginOrChallenge && !currentPath.isEmpty

                if isNewSession || finishedAfterLogin {
                    self.captured = true
                    DispatchQueue.main.async {
                        APIClient.saveInstagramWebCookies(cookies)
                        self.parent.onSessionCaptured?(sid)
                    }
                }
            }
        }
    }
}

// MARK: - Hoja de Gestión de Cuentas y Login con Web Oficial y Conexión Directa en la Nube
struct LoginSheetView: View {
    @ObservedObject var api: APIClient
    @Environment(\.dismiss) private var dismiss

    @State private var statusFeedback = ""
    @State private var isSubmitting = false
    @State private var webIsLoading = true
    @State private var webViewID = UUID()
    @State private var showingAddAccount = false
    @State private var accountToLogout: SavedLoginAccount? = nil
    @State private var showingLogoutConfirmation = false
    @State private var switchingAccountId: String? = nil

    // Pestañas de Login y Conexión en la Nube
    @State private var selectedLoginTab = 0 // 0: Web Oficial, 1: Conectar en la Nube
    @State private var cloudMethod = 0 // 0: Usuario & Contraseña, 1: Cookie sessionid
    @State private var cloudUsername = ""
    @State private var cloudPassword = ""
    @State private var cloud2FACode = ""
    @State private var cloudSessionId = ""
    @State private var isPingingServer = false
    @State private var serverPingMessage = ""
    @State private var serverLatency: Int? = nil
    @State private var serverIsOnline: Bool? = nil

    var hasAccounts: Bool {
        !api.savedAccounts.isEmpty || api.sessionStatus.logged_in
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.05, green: 0.05, blue: 0.07).ignoresSafeArea()

                if hasAccounts && !showingAddAccount {
                    accountsManagerView
                } else {
                    addAccountContainerView
                }
            }
            .navigationTitle(hasAccounts && !showingAddAccount ? "Mis Cuentas" : "Añadir Cuenta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if showingAddAccount && hasAccounts {
                        Button {
                            showingAddAccount = false
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("Cuentas")
                            }
                            .foregroundColor(.white)
                        }
                    } else {
                        Button("Cerrar") { dismiss() }
                            .foregroundColor(.white)
                    }
                }
            }
            .alert("Cerrar Sesión", isPresented: $showingLogoutConfirmation) {
                Button("Cancelar", role: .cancel) { accountToLogout = nil }
                Button("Eliminar Cuenta", role: .destructive) {
                    if let acc = accountToLogout {
                        Task {
                            await api.removeSavedAccount(acc)
                            accountToLogout = nil
                        }
                    }
                }
            } message: {
                if let acc = accountToLogout {
                    Text("¿Estás seguro de que deseas eliminar @\(acc.username) de este dispositivo?")
                } else {
                    Text("¿Estás seguro de que deseas eliminar esta cuenta?")
                }
            }
            .onAppear {
                statusFeedback = ""
            }
        }
    }

    // MARK: - Vista de Gestión y Cambio de Cuentas
    private var accountsManagerView: some View {
        ScrollView {
            VStack(spacing: 20) {
                // Header informativo
                VStack(spacing: 6) {
                    Image(systemName: "person.2.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(LinearGradient(
                            colors: [.orange, .pink, .purple],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                    Text("Cuentas de Instagram")
                        .font(.title3)
                        .fontWeight(.bold)
                        .foregroundColor(.white)
                    Text("Toca cualquier cuenta para cambiar al instante sin volver a iniciar sesión.")
                        .font(.caption)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .padding(.top, 16)

                // Diagnóstico rápido de servidores en la nube
                HStack(spacing: 8) {
                    Circle()
                        .fill(serverIsOnline == false ? Color.red : Color.green)
                        .frame(width: 8, height: 8)
                    Text("Servidor en la Nube:")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.gray)
                    Text(serverLatency != nil ? "Activo (\(serverLatency!) ms)" : "Listo")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.green)
                    Spacer()
                    Button {
                        runServerPing()
                    } label: {
                        if isPingingServer {
                            ProgressView()
                                .scaleEffect(0.6)
                                .tint(.white)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.white)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.05))
                .cornerRadius(12)
                .padding(.horizontal, 16)

                // Lista de cuentas guardadas
                VStack(spacing: 10) {
                    ForEach(api.savedAccounts) { acc in
                        let isActive = api.sessionStatus.username?.lowercased() == acc.username.lowercased()
                        let isSwitching = switchingAccountId == acc.id

                        HStack(spacing: 12) {
                            // Avatar
                            if !acc.profile_pic_url.isEmpty {
                                AsyncImage(url: api.proxyURL(for: acc.profile_pic_url, filename: "\(acc.username)_acc.jpg")) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: {
                                    Color.white.opacity(0.1)
                                }
                                .frame(width: 48, height: 48)
                                .clipShape(Circle())
                                .overlay(Circle().stroke(isActive ? Color.green : Color.white.opacity(0.2), lineWidth: 2))
                            } else {
                                ZStack {
                                    Circle()
                                        .fill(LinearGradient(
                                            colors: isActive ? [.green, .mint] : [.orange, .pink],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ))
                                        .frame(width: 48, height: 48)
                                    Text(acc.username.prefix(1).uppercased())
                                        .font(.system(size: 18, weight: .bold))
                                        .foregroundColor(.white)
                                }
                            }

                            // Info de la cuenta
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("@\(acc.username)")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundColor(.white)

                                    if isActive {
                                        Text("ACTIVA")
                                            .font(.system(size: 9, weight: .heavy))
                                            .foregroundColor(.green)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.18))
                                            .clipShape(Capsule())
                                    }
                                }

                                if !acc.full_name.isEmpty && acc.full_name.lowercased() != acc.username.lowercased() {
                                    Text(acc.full_name)
                                        .font(.system(size: 12))
                                        .foregroundColor(.gray)
                                } else {
                                    Text("Sesión lista para usar")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray.opacity(0.8))
                                }
                            }

                            Spacer()

                            // Indicador de cambio o estado
                            if isSwitching {
                                ProgressView()
                                    .tint(.white)
                                    .padding(.trailing, 4)
                            } else if isActive {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 22))
                                    .foregroundColor(.green)
                            } else {
                                Button {
                                    switchAccount(acc)
                                } label: {
                                    Text("Cambiar")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color.white.opacity(0.12))
                                        .cornerRadius(12)
                                }
                            }

                            // Botón eliminar cuenta
                            Button {
                                accountToLogout = acc
                                showingLogoutConfirmation = true
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14))
                                    .foregroundColor(.gray)
                                    .padding(8)
                            }
                        }
                        .padding(14)
                        .background(isActive ? Color.white.opacity(0.08) : Color.white.opacity(0.04))
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(isActive ? Color.green.opacity(0.4) : Color.white.opacity(0.08), lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if !isActive && !isSwitching {
                                switchAccount(acc)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)

                // Botón Añadir Otra Cuenta
                Button {
                    InstagramWebView.clearWebCookies {
                        webViewID = UUID()
                        showingAddAccount = true
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 20))
                            .foregroundColor(.pink)
                        Text("Añadir otra cuenta de Instagram")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.gray)
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.06))
                    .cornerRadius(16)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
                }
                .padding(.horizontal, 16)

                if !statusFeedback.isEmpty {
                    Text(statusFeedback)
                        .font(.footnote)
                        .foregroundColor(statusFeedback.starts(with: "✅") ? .green : .pink)
                        .padding(.horizontal, 16)
                }

                Spacer(minLength: 20)

                // Botones de acción inferiores
                VStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Listo · Volver a la App")
                            .font(.headline)
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(LinearGradient(
                                colors: [.purple, .pink, .orange],
                                startPoint: .leading,
                                endPoint: .trailing
                            ))
                            .cornerRadius(14)
                    }

                    Button(role: .destructive) {
                        Task {
                            await api.logout()
                            InstagramWebView.clearWebCookies {
                                webViewID = UUID()
                            }
                            statusFeedback = "Todas las sesiones han sido cerradas."
                        }
                    } label: {
                        Text("Cerrar todas las sesiones")
                            .font(.caption)
                            .fontWeight(.medium)
                            .foregroundColor(.pink)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
    }

    private func switchAccount(_ acc: SavedLoginAccount) {
        switchingAccountId = acc.id
        statusFeedback = "Cambiando a @\(acc.username)..."
        Task {
            await api.switchToAccount(acc)
            switchingAccountId = nil
            statusFeedback = "✅ Cambiado a @\(acc.username)"
            dismiss()
        }
    }

    // MARK: - Contenedor con Tabs para Añadir Cuenta
    private var addAccountContainerView: some View {
        VStack(spacing: 10) {
            // Selector de pestaña: Navegador Web vs Conectar en la Nube
            Picker("Modo de Conexión", selection: $selectedLoginTab) {
                Label("Navegador Web", systemImage: "safari.fill").tag(0)
                Label("Conectar en la Nube", systemImage: "icloud.fill").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 8)

            if selectedLoginTab == 0 {
                officialWebLoginView
            } else {
                directCloudLoginView
            }

            if !statusFeedback.isEmpty {
                Text(statusFeedback)
                    .font(.footnote)
                    .foregroundColor(statusFeedback.starts(with: "✅") ? .green : .pink)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Pestaña 1: Login Web Oficial
    private var officialWebLoginView: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundColor(.green)
                Text("instagram.com oficial · Detección automática al entrar")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.gray)
                    .lineLimit(1)
                Spacer()
                Button {
                    InstagramWebView.readCurrentSessionFromWebStore { sid in
                        if let sid = sid {
                            handleCapturedSession(sid)
                        } else {
                            statusFeedback = "Inicia sesión en Instagram primero y luego pulsa Conectar."
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text("Conectar")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundColor(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Color.green.opacity(0.16))
                    .clipShape(Capsule())
                }
                Button {
                    webIsLoading = true
                    webViewID = UUID()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(6)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Circle())
                }
                Button {
                    InstagramWebView.clearWebCookies {
                        webIsLoading = true
                        webViewID = UUID()
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.pink)
                        .padding(6)
                        .background(Color.pink.opacity(0.15))
                        .clipShape(Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)

            ZStack {
                InstagramWebView(
                    url: URL(string: "https://www.instagram.com/accounts/login/")!,
                    isLoading: $webIsLoading,
                    onSessionCaptured: { capturedSessionId in
                        handleCapturedSession(capturedSessionId)
                    }
                )
                .id(webViewID)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .padding(.horizontal, 12)

                if webIsLoading {
                    VStack(spacing: 8) {
                        ProgressView()
                            .tint(.white)
                        Text("Cargando Instagram...")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.8))
                    }
                    .padding(16)
                    .background(.ultraThinMaterial)
                    .cornerRadius(12)
                }

                if isSubmitting {
                    ZStack {
                        Color.black.opacity(0.75).ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                                .scaleEffect(1.3)
                                .tint(.white)
                            Text("¡Sesión de Instagram Detectada!")
                                .font(.headline)
                                .foregroundColor(.white)
                            Text("Conectando tu cuenta con IG Saver Pro...")
                                .font(.subheadline)
                                .foregroundColor(.white.opacity(0.8))
                        }
                        .padding(24)
                        .background(
                            RoundedRectangle(cornerRadius: 16)
                                .fill(Color(red: 0.12, green: 0.12, blue: 0.16))
                        )
                        .shadow(radius: 20)
                    }
                }
            }
        }
    }

    // MARK: - Pestaña 2: Conexión Directa en la Nube
    private var directCloudLoginView: some View {
        ScrollView {
            VStack(spacing: 16) {
                // Tarjeta de Estado y Despertador de Servidores
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(serverIsOnline == false ? Color.red : Color.green)
                            .frame(width: 10, height: 10)
                        
                        Text(serverIsOnline == false ? "Servidor desconectado" : "Servidores en la Nube Activos")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)

                        Spacer()

                        if let lat = serverLatency {
                            Text("\(lat) ms")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.green)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.green.opacity(0.15))
                                .cornerRadius(8)
                        }

                        Button {
                            runServerPing()
                        } label: {
                            if isPingingServer {
                                ProgressView()
                                    .scaleEffect(0.7)
                                    .tint(.white)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(6)
                                    .background(Color.white.opacity(0.15))
                                    .clipShape(Circle())
                            }
                        }
                    }

                    if !serverPingMessage.isEmpty {
                        Text(serverPingMessage)
                            .font(.system(size: 11))
                            .foregroundColor(.gray)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(14)
                .background(Color.white.opacity(0.06))
                .cornerRadius(14)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
                .padding(.horizontal, 16)

                // Sub-selector de método en la nube
                Picker("Método en la Nube", selection: $cloudMethod) {
                    Text("Usuario y Contraseña").tag(0)
                    Text("Cookie sessionid").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)

                if cloudMethod == 0 {
                    // Formulario de credenciales
                    VStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Usuario")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.gray)
                            HStack {
                                Image(systemName: "at")
                                    .foregroundColor(.gray)
                                TextField("usuario_de_instagram", text: $cloudUsername)
                                    .autocapitalization(.none)
                                    .disableAutocorrection(true)
                                    .foregroundColor(.white)
                            }
                            .padding(12)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(12)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Contraseña")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.gray)
                            HStack {
                                Image(systemName: "lock")
                                    .foregroundColor(.gray)
                                SecureField("••••••••••••", text: $cloudPassword)
                                    .foregroundColor(.white)
                            }
                            .padding(12)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(12)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Código 2FA")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.gray)
                                Text("(opcional si tienes 2 pasos)")
                                    .font(.system(size: 11))
                                    .foregroundColor(.gray.opacity(0.7))
                            }
                            HStack {
                                Image(systemName: "shield.checkered")
                                    .foregroundColor(.gray)
                                TextField("123456", text: $cloud2FACode)
                                    .keyboardType(.numberPad)
                                    .foregroundColor(.white)
                            }
                            .padding(12)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(12)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                        }

                        Button {
                            submitCloudCredentials()
                        } label: {
                            HStack {
                                if isSubmitting {
                                    ProgressView()
                                        .tint(.white)
                                        .padding(.trailing, 4)
                                }
                                Image(systemName: "icloud.and.arrow.up.fill")
                                Text(isSubmitting ? "Conectando con la Nube..." : "Conectar Directamente en la Nube")
                                    .fontWeight(.bold)
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(LinearGradient(
                                colors: [.purple, .pink, .orange],
                                startPoint: .leading,
                                endPoint: .trailing
                            ))
                            .cornerRadius(14)
                        }
                        .disabled(isSubmitting || cloudUsername.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || cloudPassword.isEmpty)
                        .opacity((cloudUsername.isEmpty || cloudPassword.isEmpty) ? 0.6 : 1.0)
                        .padding(.top, 4)
                    }
                    .padding(16)
                    .background(Color.white.opacity(0.04))
                    .cornerRadius(16)
                    .padding(.horizontal, 16)
                } else {
                    // Formulario de Cookie sessionid
                    VStack(spacing: 12) {
                        Text("Pega el valor de la cookie 'sessionid' de tu cuenta de Instagram. Se conecta al instante sin retos ni verificaciones adicionales.")
                            .font(.system(size: 12))
                            .foregroundColor(.gray)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Valor de sessionid")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.gray)
                                Spacer()
                                Button {
                                    if let paste = UIPasteboard.general.string {
                                        cloudSessionId = paste
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "doc.on.clipboard")
                                        Text("Pegar")
                                    }
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.pink)
                                }
                            }

                            HStack {
                                Image(systemName: "key.fill")
                                    .foregroundColor(.gray)
                                TextField("6871234567%3A...", text: $cloudSessionId)
                                    .autocapitalization(.none)
                                    .disableAutocorrection(true)
                                    .foregroundColor(.white)
                            }
                            .padding(12)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(12)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.12), lineWidth: 1))
                        }

                        Button {
                            submitCloudSessionId()
                        } label: {
                            HStack {
                                if isSubmitting {
                                    ProgressView()
                                        .tint(.white)
                                        .padding(.trailing, 4)
                                }
                                Image(systemName: "bolt.fill")
                                Text(isSubmitting ? "Conectando..." : "Conectar con sessionid")
                                    .fontWeight(.bold)
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(LinearGradient(
                                colors: [.purple, .pink, .orange],
                                startPoint: .leading,
                                endPoint: .trailing
                            ))
                            .cornerRadius(14)
                        }
                        .disabled(isSubmitting || cloudSessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .opacity(cloudSessionId.isEmpty ? 0.6 : 1.0)
                        .padding(.top, 4)
                    }
                    .padding(16)
                    .background(Color.white.opacity(0.04))
                    .cornerRadius(16)
                    .padding(.horizontal, 16)
                }

                Text("Conexión cifrada a través de Cloudflare Edge y Render Cloud.")
                    .font(.system(size: 11))
                    .foregroundColor(.gray.opacity(0.7))
                    .padding(.top, 8)
            }
            .padding(.vertical, 8)
        }
        .onAppear {
            if serverLatency == nil {
                runServerPing()
            }
        }
    }

    private func runServerPing() {
        guard !isPingingServer else { return }
        isPingingServer = true
        serverPingMessage = "Comprobando conexión con la nube..."
        Task {
            let res = await api.pingCloudServers()
            isPingingServer = false
            serverLatency = res.latencyMs
            serverIsOnline = res.gateway && res.backend
            serverPingMessage = res.message
        }
    }

    private func submitCloudCredentials() {
        guard !isSubmitting else { return }
        isSubmitting = true
        statusFeedback = "Conectando cuenta en la nube..."
        Task {
            do {
                let msg = try await api.loginWithCredentials(
                    username: cloudUsername,
                    password: cloudPassword,
                    verificationCode: cloud2FACode
                )
                api.toastMessage = "✅ \(msg)"
                isSubmitting = false
                showingAddAccount = false
                dismiss()
            } catch {
                isSubmitting = false
                statusFeedback = "❌ \(error.localizedDescription)"
            }
        }
    }

    private func submitCloudSessionId() {
        guard !isSubmitting else { return }
        isSubmitting = true
        statusFeedback = "Conectando cookie sessionid en la nube..."
        Task {
            do {
                let msg = try await api.connectWithSessionId(cloudSessionId)
                api.toastMessage = "✅ \(msg)"
                isSubmitting = false
                showingAddAccount = false
                dismiss()
            } catch {
                isSubmitting = false
                statusFeedback = "❌ \(error.localizedDescription)"
            }
        }
    }

    private func handleCapturedSession(_ sid: String) {
        guard !isSubmitting else { return }
        isSubmitting = true
        statusFeedback = "Conectando tu cuenta desde este iPhone..."
        Task {
            do {
                let msg = try await api.connectWithSessionId(sid)
                api.toastMessage = msg.hasPrefix("✅") ? msg : "✅ \(msg)"
                isSubmitting = false
                showingAddAccount = false
                dismiss()
            } catch {
                isSubmitting = false
                statusFeedback = "❌ \(error.localizedDescription)"
            }
        }
    }
}


// MARK: - Modal de Seguidores y Seguidos
struct FollowListSheetView: View {
    let session: FollowListSession
    @ObservedObject var api: APIClient
    let onSelectUser: (SearchUser) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: String
    @State private var users: [FollowUser] = []
    @State private var nextCursor: String = ""
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String? = nil
    @State private var searchQuery: String = ""
    @State private var searchTask: Task<Void, Never>? = nil

    init(session: FollowListSession, api: APIClient, onSelectUser: @escaping (SearchUser) -> Void) {
        self.session = session
        self.api = api
        self.onSelectUser = onSelectUser
        _selectedTab = State(initialValue: session.initialTab)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.05, green: 0.05, blue: 0.07).ignoresSafeArea()

                VStack(spacing: 12) {
                    // Selector Seguidores / Seguidos
                    Picker("Lista", selection: $selectedTab) {
                        Text("Seguidores (\(session.followerCount))").tag("followers")
                        Text("Seguidos (\(session.followingCount))").tag("following")
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .onChange(of: selectedTab) { _ in
                        searchQuery = ""
                        Task { await loadList(reset: true) }
                    }

                    // Buscador dentro de la lista
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.gray)
                            .font(.system(size: 14))
                        TextField("Buscar usuario en esta lista...", text: $searchQuery)
                            .autocapitalization(.none)
                            .disableAutocorrection(true)
                            .foregroundColor(.white)
                            .font(.system(size: 14))
                            .onChange(of: searchQuery) { newValue in
                                searchTask?.cancel()
                                searchTask = Task {
                                    try? await Task.sleep(nanoseconds: 380_000_000)
                                    guard !Task.isCancelled else { return }
                                    await loadList(reset: true)
                                }
                            }
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                                Task { await loadList(reset: true) }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundColor(.gray)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.07))
                    .cornerRadius(12)
                    .padding(.horizontal, 16)

                    // Contenido de la lista
                    if isLoading && users.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            ProgressView().tint(.pink).scaleEffect(1.2)
                            Text(selectedTab == "followers" ? "Cargando seguidores..." : "Cargando seguidos...")
                                .font(.caption)
                                .foregroundColor(.gray)
                        }
                        Spacer()
                    } else if let err = errorMessage, users.isEmpty {
                        Spacer()
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 32))
                                .foregroundColor(.pink)
                            Text(err)
                                .font(.footnote)
                                .foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                            Button("Reintentar") {
                                Task { await loadList(reset: true) }
                            }
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Color.pink.opacity(0.25))
                            .cornerRadius(10)
                        }
                        Spacer()
                    } else if users.isEmpty {
                        Spacer()
                        Text("No se encontraron usuarios.")
                            .font(.footnote)
                            .foregroundColor(.gray)
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(users) { user in
                                    Button {
                                        let target = SearchUser(
                                            pk: user.pk,
                                            username: user.username,
                                            full_name: user.full_name,
                                            profile_pic_url: user.profile_pic_url,
                                            is_private: user.is_private,
                                            is_verified: user.is_verified,
                                            has_stories: user.has_stories ?? false,
                                            following: false
                                        )
                                        onSelectUser(target)
                                    } label: {
                                        HStack(spacing: 12) {
                                            AsyncImage(url: api.proxyURL(for: user.profile_pic_url, filename: "\(user.username)_fl.jpg")) { img in
                                                img.resizable().scaledToFill()
                                            } placeholder: {
                                                Color.white.opacity(0.1)
                                            }
                                            .frame(width: 44, height: 44)
                                            .clipShape(Circle())
                                            .overlay(
                                                Circle().stroke(
                                                    (user.has_stories == true)
                                                        ? LinearGradient(colors: [.orange, .pink, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                                                        : LinearGradient(colors: [Color.white.opacity(0.15)], startPoint: .top, endPoint: .bottom),
                                                    lineWidth: (user.has_stories == true) ? 2 : 1
                                                )
                                            )

                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 4) {
                                                    Text("@\(user.username)")
                                                        .font(.system(size: 14, weight: .bold))
                                                        .foregroundColor(.white)
                                                        .lineLimit(1)
                                                    if user.is_verified {
                                                        Image(systemName: "checkmark.seal.fill")
                                                            .font(.system(size: 11))
                                                            .foregroundColor(.blue)
                                                    }
                                                    if user.is_private {
                                                        Image(systemName: "lock.fill")
                                                            .font(.system(size: 10))
                                                            .foregroundColor(.gray)
                                                    }
                                                }
                                                if !user.full_name.isEmpty {
                                                    Text(user.full_name)
                                                        .font(.system(size: 12))
                                                        .foregroundColor(.gray)
                                                        .lineLimit(1)
                                                }
                                            }

                                            Spacer()

                                            Text("Ver")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundColor(.pink)
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundColor(.gray)
                                        }
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 10)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Divider()
                                        .background(Color.white.opacity(0.06))
                                        .padding(.leading, 72)
                                }

                                if !nextCursor.isEmpty {
                                    Button {
                                        Task { await loadList(reset: false) }
                                    } label: {
                                        HStack(spacing: 8) {
                                            if isLoadingMore {
                                                ProgressView().tint(.white).scaleEffect(0.8)
                                            }
                                            Text(isLoadingMore ? "Cargando más..." : "⚡ Cargar más usuarios")
                                                .font(.system(size: 13, weight: .bold))
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 12)
                                        .background(Color.white.opacity(0.09))
                                        .foregroundColor(.white)
                                        .cornerRadius(12)
                                    }
                                    .disabled(isLoadingMore)
                                    .padding(16)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("@\(session.username)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                        .foregroundColor(.white)
                }
            }
            .task {
                await loadList(reset: true)
            }
        }
    }

    private func loadList(reset: Bool) async {
        if reset {
            isLoading = true
            errorMessage = nil
            nextCursor = ""
            users = []
        } else {
            guard !isLoadingMore && !nextCursor.isEmpty else { return }
            isLoadingMore = true
        }
        defer {
            isLoading = false
            isLoadingMore = false
        }

        do {
            let resp = try await api.fetchFollowList(
                userId: session.userId,
                type: selectedTab,
                cursor: reset ? "" : nextCursor,
                query: searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if reset {
                users = resp.users
            } else {
                let existing = Set(users.map { $0.pk })
                let newOnes = resp.users.filter { !existing.contains($0.pk) }
                users.append(contentsOf: newOnes)
            }
            nextCursor = resp.next_cursor
        } catch {
            if reset {
                errorMessage = error.localizedDescription
            }
        }
    }
}


// MARK: - Decoración Navideña (Nieve y Luces)
struct ChristmasSnowOverlayView: View {
    private let flakeCount = 38

    private func drawSnow(in context: inout GraphicsContext, size: CGSize, t: Double) {
        let w = Double(size.width)
        let h = Double(size.height)
        guard w > 0, h > 0 else { return }
        for i in 0..<flakeCount {
            let di = Double(i)
            let seed = di * 1.61803398875
            let frac = seed.truncatingRemainder(dividingBy: 1.0)
            let speed = 22.0 + frac * 34.0
            let pct = (di * 73.13).truncatingRemainder(dividingBy: 100.0) / 100.0
            let startX = pct * w
            let freq = 0.7 + Double(i % 5) * 0.15
            let drift = sin(t * freq + seed * 6.0) * 18.0
            let yRaw = (t * speed + di * 47.0).truncatingRemainder(dividingBy: h + 20.0)
            let y = yRaw - 10.0
            let xRaw = (startX + drift).truncatingRemainder(dividingBy: w)
            let x = xRaw < 0 ? xRaw + w : xRaw
            let r = 1.4 + Double(i % 4) * 0.65
            let op = 0.25 + Double(i % 5) * 0.12
            let rect = CGRect(x: x - r, y: y - r, width: r * 2.0, height: r * 2.0)
            context.fill(Path(ellipseIn: rect), with: .color(Color.white.opacity(op)))
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                drawSnow(in: &context, size: size, t: t)
            }
        }
    }
}

struct ChristmasLightsGarlandView: View {
    @State private var glow = false
    private let bulbColors: [Color] = [.red, .yellow, .green, Color(red: 1.0, green: 0.95, blue: 0.7)]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<12, id: \.self) { idx in
                let color = bulbColors[idx % bulbColors.count]
                let isEven = idx % 2 == 0
                VStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.white.opacity(0.18))
                        .frame(height: 1.5)
                    Capsule()
                        .fill(color)
                        .frame(width: 7, height: 10)
                        .shadow(color: color.opacity(glow == isEven ? 0.95 : 0.35), radius: glow == isEven ? 6 : 2)
                        .opacity(glow == isEven ? 1.0 : 0.45)
                        .padding(.top, 1)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 2)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                glow = true
            }
        }
    }
}

// MARK: - Horario Secreto, Face ID y Configuración de Privacidad
enum PrivacyScheduleHelper {
    static let secretPasscode = "120624"

    /// Activo de Lunes (2) a Viernes (6), de 19:00 (7:00 PM) a 21:59 (10:00 PM).
    static func isSecretChristmasWindow(date: Date = Date()) -> Bool {
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: date)
        let hour = cal.component(.hour, from: date)
        return (2...6).contains(weekday) && (19..<22).contains(hour)
    }
}

struct SettingsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var api: APIClient
    @Binding var isChristmasMode: Bool
    @Binding var faceIdEnabled: Bool
    @Binding var privacyScheduleEnabled: Bool
    @Binding var blockBlastDisguiseEnabled: Bool
    @Binding var favAccountsJSON: String
    @Binding var recentSearchesJSON: String
    var onLockToBlockBlast: () -> Void
    var onOpenStoryHistory: () -> Void

    @State private var vaultUserInput: String = ""
    @State private var vaultPassInput: String = ""
    @State private var vaultFeedback: String = ""
    @State private var vaultIsError: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.05, green: 0.05, blue: 0.08).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        // Cuenta de Respaldo en la Nube
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Cuenta de Respaldo en la Nube", systemImage: "icloud.and.arrow.up.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)

                            if api.isVaultLoggedIn {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("☁️ @\(api.vaultUsername)")
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundColor(.green)
                                        Text("Todos tus datos se guardan automáticamente")
                                            .font(.system(size: 11))
                                            .foregroundColor(.gray)
                                    }
                                    Spacer()
                                    Button("Salir") {
                                        api.vaultLogout()
                                        vaultFeedback = ""
                                    }
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.red)
                                }

                                Button {
                                    Task {
                                        let res = await api.vaultSyncNow(favoritesJSON: favAccountsJSON, recentsJSON: recentSearchesJSON, showToast: true)
                                        if let f = res.favoritesJSON { favAccountsJSON = f }
                                        if let r = res.recentsJSON { recentSearchesJSON = r }
                                        vaultIsError = false
                                        vaultFeedback = "✅ Datos respaldados y sincronizados."
                                    }
                                } label: {
                                    HStack {
                                        if api.isVaultSyncing {
                                            ProgressView().tint(.green)
                                        } else {
                                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                        }
                                        Text(api.isVaultSyncing ? "Sincronizando..." : "Sincronizar y respaldar ahora")
                                    }
                                    .font(.system(size: 13, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.green.opacity(0.18))
                                    .foregroundColor(.green)
                                    .cornerRadius(12)
                                }
                            } else {
                                Text("Inicia sesión o crea una cuenta para guardar tus historias, favoritas, recientes y cuentas en la nube sin perder nada.")
                                    .font(.system(size: 11))
                                    .foregroundColor(.gray)

                                TextField("Usuario de respaldo", text: $vaultUserInput)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled(true)
                                    .padding(11)
                                    .background(Color.white.opacity(0.08))
                                    .foregroundColor(.white)
                                    .cornerRadius(10)

                                SecureField("Contraseña", text: $vaultPassInput)
                                    .padding(11)
                                    .background(Color.white.opacity(0.08))
                                    .foregroundColor(.white)
                                    .cornerRadius(10)

                                HStack(spacing: 10) {
                                    Button {
                                        Task { await submitVaultAuth(mode: "login") }
                                    } label: {
                                        Text("Iniciar sesión")
                                            .font(.system(size: 13, weight: .bold))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 10)
                                            .background(LinearGradient(colors: [.pink, .purple], startPoint: .leading, endPoint: .trailing))
                                            .foregroundColor(.white)
                                            .cornerRadius(10)
                                    }
                                    Button {
                                        Task { await submitVaultAuth(mode: "register") }
                                    } label: {
                                        Text("Crear cuenta")
                                            .font(.system(size: 13, weight: .bold))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 10)
                                            .background(Color.white.opacity(0.12))
                                            .foregroundColor(.white)
                                            .cornerRadius(10)
                                    }
                                }
                            }

                            if !vaultFeedback.isEmpty {
                                Text(vaultFeedback)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(vaultIsError ? .red : .green)
                            }
                        }
                        .padding(16)
                        .background(Color.white.opacity(0.05))
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.blue.opacity(0.28), lineWidth: 1)
                        )

                        // Modo Disfraz Block Blast
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Modo Disfraz (Block Blast)", systemImage: "square.grid.3x3.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)

                            Toggle(isOn: $blockBlastDisguiseEnabled) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Abrir como Block Blast")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("Se desbloquea escribiendo el código en el buscador")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                }
                            }
                            .tint(.orange)

                            Button {
                                onLockToBlockBlast()
                            } label: {
                                HStack {
                                    Image(systemName: "gamecontroller.fill")
                                    Text("Volver a Block Blast ahora")
                                }
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.orange.opacity(0.18))
                                .foregroundColor(.orange)
                                .cornerRadius(12)
                            }
                        }
                        .padding(16)
                        .background(Color.white.opacity(0.05))
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.orange.opacity(0.28), lineWidth: 1)
                        )

                        VStack(alignment: .leading, spacing: 14) {
                            Label("Privacidad y Acceso", systemImage: "lock.shield.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)

                            Toggle(isOn: $faceIdEnabled) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Face ID al entrar")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("Solicita autenticación biométrica al abrir la app")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                }
                            }
                            .tint(.pink)

                            Divider().background(Color.white.opacity(0.08))

                            Toggle(isOn: $privacyScheduleEnabled) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Pantalla de Privacidad")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("Modo discreto programado (Lun–Vie, 7:00 PM – 10:00 PM)")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                }
                            }
                            .tint(.green)
                        }
                        .padding(16)
                        .background(Color.white.opacity(0.05))
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.white.opacity(0.09), lineWidth: 1)
                        )

                        VStack(alignment: .leading, spacing: 14) {
                            Label("Conexión con tu Propia IP", systemImage: "iphone.radiowaves.left.and.right")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)

                            Toggle(isOn: Binding(
                                get: { api.useLocalIPDirectMode },
                                set: { api.setLocalIPDirectMode($0) }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Conectar desde mi propia IP")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("Usa la IP y cookies de tu iPhone para evitar alertas de login en otro lugar y mantener tu sesión activa")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                }
                            }
                            .tint(.green)

                            Button {
                                Task { _ = await api.relinkSessionSilentlyFromDevice(showToast: true) }
                            } label: {
                                HStack {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                    Text("Re-vincular sesión sin contraseña")
                                }
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.green.opacity(0.18))
                                .foregroundColor(.green)
                                .cornerRadius(12)
                            }
                        }
                        .padding(16)
                        .background(Color.white.opacity(0.05))
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.green.opacity(0.25), lineWidth: 1)
                        )

                        VStack(alignment: .leading, spacing: 14) {
                            Label("Historial de Historias", systemImage: "clock.arrow.circlepath")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)

                            Toggle(isOn: Binding(
                                get: { api.autoSaveViewedStories },
                                set: { api.setAutoSaveViewedStories($0) }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Modo guardado al ver historias")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("Guarda automáticamente cada historia que veas para descargarla después")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                }
                            }
                            .tint(.green)

                            Button {
                                onOpenStoryHistory()
                            } label: {
                                HStack {
                                    Image(systemName: "clock.arrow.circlepath")
                                    Text("Ver historial de historias (\(api.storyHistory.count))")
                                }
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.purple.opacity(0.2))
                                .foregroundColor(Color(red: 0.91, green: 0.84, blue: 1.0))
                                .cornerRadius(12)
                            }

                            Button {
                                api.clearAllCaches()
                            } label: {
                                HStack {
                                    Image(systemName: "trash.circle.fill")
                                    Text("Borrar caché de perfiles y red")
                                }
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.red.opacity(0.16))
                                .foregroundColor(.red)
                                .cornerRadius(12)
                            }
                        }
                        .padding(16)
                        .background(Color.white.opacity(0.05))
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.white.opacity(0.09), lineWidth: 1)
                        )

                        VStack(alignment: .leading, spacing: 14) {
                            Label("Apariencia", systemImage: "sparkles")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)

                            Toggle(isOn: $isChristmasMode) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Modo Navideño 🎄")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("Nieve, luces festivas y paleta invernal")
                                        .font(.system(size: 11))
                                        .foregroundColor(.gray)
                                }
                            }
                            .tint(.red)
                        }
                        .padding(16)
                        .background(Color.white.opacity(0.05))
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.white.opacity(0.09), lineWidth: 1)
                        )
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Configuración")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .foregroundColor(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func submitVaultAuth(mode: String) async {
        vaultFeedback = "Conectando..."
        vaultIsError = false
        do {
            let res = try await api.vaultAuthenticate(
                mode: mode,
                username: vaultUserInput,
                password: vaultPassInput,
                favoritesJSON: favAccountsJSON,
                recentsJSON: recentSearchesJSON
            )
            if let f = res.favoritesJSON { favAccountsJSON = f }
            if let r = res.recentsJSON { recentSearchesJSON = r }
            vaultPassInput = ""
            vaultIsError = false
            vaultFeedback = "✅ Cuenta @\(api.vaultUsername) vinculada y datos respaldados."
        } catch {
            vaultIsError = true
            vaultFeedback = "⚠️ \(error.localizedDescription)"
        }
    }
}

struct AppPrivacyGateView: View {
    let isSecretChristmasMode: Bool
    let onUnlock: () -> Void

    @State private var enteredCode = ""
    @State private var shakeOffset: CGFloat = 0
    @State private var isAuthenticating = false
    @State private var authError = ""

    private var formattedFestiveDate: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_MX")
        f.dateFormat = "EEEE, d 'de' MMMM"
        return f.string(from: Date()).capitalized
    }

    var body: some View {
        ZStack {
            if isSecretChristmasMode {
                secretChristmasGate
            } else {
                faceIdGate
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if !isSecretChristmasMode {
                authenticateWithFaceID()
            }
        }
    }

    private var secretChristmasGate: some View {
        ZStack {
            Color(red: 0.03, green: 0.055, blue: 0.085).ignoresSafeArea()
            RadialGradient(
                colors: [Color.red.opacity(0.28), Color.clear],
                center: .topLeading,
                startRadius: 10,
                endRadius: 360
            ).ignoresSafeArea()
            RadialGradient(
                colors: [Color.green.opacity(0.24), Color.clear],
                center: .topTrailing,
                startRadius: 10,
                endRadius: 360
            ).ignoresSafeArea()
            RadialGradient(
                colors: [Color.yellow.opacity(0.10), Color.clear],
                center: .bottom,
                startRadius: 10,
                endRadius: 380
            ).ignoresSafeArea()

            ChristmasSnowOverlayView()
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack {
                ChristmasLightsGarlandView()
                Spacer()
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)

            VStack(spacing: 24) {
                Spacer()

                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [Color.red.opacity(0.35), Color.green.opacity(0.25)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 72, height: 72)
                            .overlay(
                                Circle().stroke(Color.yellow.opacity(0.45), lineWidth: 1.2)
                            )
                        Image(systemName: "snowflake")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundColor(.white)
                            .shadow(color: .yellow.opacity(0.4), radius: 8)
                    }

                    Text("Felices Fiestas")
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundColor(.white)

                    Text(formattedFestiveDate)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.65))
                }

                // 6 puntos discretos de entrada
                HStack(spacing: 14) {
                    ForEach(0..<6, id: \.self) { idx in
                        let filled = idx < enteredCode.count
                        Circle()
                            .fill(filled ? Color.white : Color.white.opacity(0.14))
                            .frame(width: 12, height: 12)
                            .overlay(
                                Circle().stroke(Color.white.opacity(0.30), lineWidth: 1)
                            )
                            .scaleEffect(filled ? 1.12 : 1.0)
                            .animation(.easeOut(duration: 0.12), value: enteredCode.count)
                    }
                }
                .offset(x: shakeOffset)
                .padding(.vertical, 6)

                // Teclado numérico discreto
                VStack(spacing: 12) {
                    ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                        HStack(spacing: 22) {
                            ForEach(row, id: \.self) { digit in
                                keypadButton(label: "\(digit)") {
                                    appendDigit("\(digit)")
                                }
                            }
                        }
                    }
                    HStack(spacing: 22) {
                        Button {
                            enteredCode = ""
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundColor(.white.opacity(0.55))
                                .frame(width: 68, height: 68)
                        }

                        keypadButton(label: "0") {
                            appendDigit("0")
                        }

                        Button {
                            if !enteredCode.isEmpty {
                                enteredCode.removeLast()
                            }
                        } label: {
                            Image(systemName: "delete.left")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundColor(.white.opacity(0.75))
                                .frame(width: 68, height: 68)
                        }
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 24)
        }
    }

    private func keypadButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 26, weight: .medium, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 68, height: 68)
                .background(Color.white.opacity(0.10))
                .overlay(
                    Circle().stroke(Color.white.opacity(0.16), lineWidth: 1)
                )
                .clipShape(Circle())
        }
    }

    private func appendDigit(_ d: String) {
        guard enteredCode.count < 6 else { return }
        enteredCode.append(d)
        if enteredCode.count == 6 {
            if enteredCode == PrivacyScheduleHelper.secretPasscode {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onUnlock()
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                withAnimation(.easeInOut(duration: 0.06).repeatCount(4, autoreverses: true)) {
                    shakeOffset = 10
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) {
                    shakeOffset = 0
                    enteredCode = ""
                }
            }
        }
    }

    private var faceIdGate: some View {
        ZStack {
            Color(red: 0.04, green: 0.04, blue: 0.06).ignoresSafeArea()
            VStack(spacing: 22) {
                Spacer()
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color.purple.opacity(0.35), Color.pink.opacity(0.30)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 84, height: 84)
                    Image(systemName: "faceid")
                        .font(.system(size: 38, weight: .medium))
                        .foregroundColor(.white)
                }

                VStack(spacing: 6) {
                    Text("IG Saver Pro")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(.white)
                    Text("Desbloquea con Face ID para continuar")
                        .font(.system(size: 13))
                        .foregroundColor(.gray)
                }

                if !authError.isEmpty {
                    Text(authError)
                        .font(.caption)
                        .foregroundColor(.pink)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)
                }

                Button {
                    authenticateWithFaceID()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "faceid")
                        Text(isAuthenticating ? "Verificando..." : "Desbloquear con Face ID")
                            .fontWeight(.semibold)
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 13)
                    .background(
                        LinearGradient(
                            colors: [.purple, .pink, .orange],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .cornerRadius(14)
                }
                .disabled(isAuthenticating)

                Spacer()
            }
        }
    }

    private func authenticateWithFaceID() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        authError = ""
        let context = LAContext()
        context.localizedFallbackTitle = "Usar código del iPhone"
        var err: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err)
            ? .deviceOwnerAuthentication
            : .deviceOwnerAuthenticationWithBiometrics

        context.evaluatePolicy(policy, localizedReason: "Accede de forma privada a IG Saver Pro") { success, evalError in
            DispatchQueue.main.async {
                isAuthenticating = false
                if success {
                    onUnlock()
                } else if let evalError {
                    authError = evalError.localizedDescription
                }
            }
        }
    }
}



// MARK: - Historial de Historias Vistas y Descargadas (Global y Por Cuenta)
struct StoryHistorySheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var api: APIClient
    let filterUsername: String?
    var initialFilter: String = "all"
    var onSelectUsername: ((String) -> Void)? = nil

    @State private var filterMode: String

    init(
        api: APIClient,
        filterUsername: String?,
        initialFilter: String = "all",
        onSelectUsername: ((String) -> Void)? = nil
    ) {
        self._api = ObservedObject(wrappedValue: api)
        self.filterUsername = filterUsername
        self.initialFilter = initialFilter
        self.onSelectUsername = onSelectUsername
        self._filterMode = State(initialValue: initialFilter)
    }
    @State private var searchQuery: String = ""
    @State private var innerStorySession: StoryViewerSession?
    @State private var downloadingIds: Set<String> = []

    private var baseEntries: [StoryHistoryEntry] {
        if let u = filterUsername, !u.isEmpty {
            return api.storyHistoryForAccount(u)
        }
        return api.storyHistory
    }

    private var filteredEntries: [StoryHistoryEntry] {
        var list = baseEntries
        if filterMode == "downloaded" {
            list = list.filter { $0.downloaded }
        } else if filterMode == "viewed" {
            list = list.filter { $0.viewed }
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter { entry in
                entry.username.lowercased().contains(q) ||
                entry.highlight_title.lowercased().contains(q) ||
                (entry.source_type == "story" && "historia activa".contains(q)) ||
                entry.media_type.lowercased().contains(q)
            }
        }
        return list
    }

    private var headerTitle: String {
        if let u = filterUsername, !u.isEmpty {
            return "Historias de @\(u)"
        }
        return "Historial de Historias"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.05, green: 0.05, blue: 0.08).ignoresSafeArea()

                VStack(spacing: 12) {
                    // Banner de Modo Guardado Automático
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("💾 Modo guardado al ver historias")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                            Text(api.autoSaveViewedStories
                                 ? "Activo: cada historia que ves se guarda para descargarla después"
                                 : "Desactivado: solo se guardarán las historias que descargues")
                                .font(.system(size: 11))
                                .foregroundColor(.gray)
                        }
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { api.autoSaveViewedStories },
                            set: { api.setAutoSaveViewedStories($0) }
                        ))
                        .labelsHidden()
                        .tint(.green)
                    }
                    .padding(12)
                    .background(api.autoSaveViewedStories ? Color.green.opacity(0.12) : Color.white.opacity(0.05))
                    .cornerRadius(14)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(api.autoSaveViewedStories ? Color.green.opacity(0.35) : Color.white.opacity(0.08), lineWidth: 1)
                    )
                    .padding(.horizontal, 16)

                    // Filtros rápidos
                    HStack(spacing: 8) {
                        filterPill(id: "all", title: "Todas (\(baseEntries.count))")
                        filterPill(id: "downloaded", title: "📥 Descargadas (\(baseEntries.filter { $0.downloaded }.count))")
                        filterPill(id: "viewed", title: "👁️ Vistas (\(baseEntries.filter { $0.viewed }.count))")
                    }
                    .padding(.horizontal, 16)

                    // Buscador
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.gray)
                        TextField(
                            filterUsername == nil ? "Buscar por @usuario o destacada..." : "Filtrar por nombre de destacada...",
                            text: $searchQuery
                        )
                        .foregroundColor(.white)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        if !searchQuery.isEmpty {
                            Button { searchQuery = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundColor(.gray)
                            }
                        }
                    }
                    .padding(11)
                    .background(Color.white.opacity(0.07))
                    .cornerRadius(12)
                    .padding(.horizontal, 16)

                    if filteredEntries.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 38))
                                .foregroundColor(.gray.opacity(0.6))
                            Text(baseEntries.isEmpty
                                 ? "Aún no hay historias guardadas aquí."
                                 : "No hay historias que coincidan con el filtro.")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                            if baseEntries.isEmpty {
                                Text("Al ver o descargar cualquier historia o destacada aparecerá aquí automáticamente.")
                                    .font(.system(size: 12))
                                    .foregroundColor(.gray.opacity(0.8))
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 28)
                            }
                        }
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 10) {
                                ForEach(filteredEntries) { entry in
                                    storyHistoryCard(entry)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 24)
                        }
                    }
                }
                .padding(.top, 8)

                if let session = innerStorySession {
                    AnonymousStoryPlayerView(
                        session: session,
                        api: api,
                        onClose: { innerStorySession = nil }
                    )
                    .transition(.opacity)
                    .zIndex(20)
                }

                if innerStorySession == nil {
                    VStack {
                        Spacer()
                        ModalFeedbackBanner(api: api)
                            .padding(.bottom, 16)
                    }
                    .zIndex(25)
                }
            }
            .navigationTitle(headerTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(innerStorySession == nil ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                        .foregroundColor(.white)
                }
                if !baseEntries.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Limpiar") {
                            api.clearStoryHistory(forAccount: filterUsername)
                        }
                        .foregroundColor(.pink)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func filterPill(id: String, title: String) -> some View {
        let active = filterMode == id
        return Button {
            filterMode = id
        } label: {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity)
                .background(active ? Color.pink.opacity(0.25) : Color.white.opacity(0.06))
                .foregroundColor(active ? .white : .gray)
                .overlay(
                    Capsule().stroke(active ? Color.pink.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1)
                )
                .clipShape(Capsule())
        }
    }

    private func storyHistoryCard(_ entry: StoryHistoryEntry) -> some View {
        HStack(spacing: 12) {
            storyHistoryThumb(entry)
            storyHistoryDetails(entry)
        }
        .padding(10)
        .background(Color.white.opacity(0.05))
        .cornerRadius(14)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func storyHistoryThumb(_ entry: StoryHistoryEntry) -> some View {
        ZStack(alignment: .bottomLeading) {
            SmartThumbnailView(
                rawURL: entry.thumbnail,
                filename: entry.filename,
                api: api,
                contentMode: .fill
            )
            .frame(width: 62, height: 92)
            .clipped()
            .cornerRadius(10)

            Text(entry.media_type == "video" ? "▶ Video" : "📷 Foto")
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.75))
                .cornerRadius(5)
                .padding(4)
        }
        .onTapGesture {
            openEntryViewer(entry)
        }
    }

    private func storyHistoryDetails(_ entry: StoryHistoryEntry) -> some View {
        let isHighlight = entry.source_type == "highlight" && !entry.highlight_title.isEmpty
        return VStack(alignment: .leading, spacing: 5) {
            if filterUsername == nil {
                Button {
                    onSelectUsername?(entry.username)
                } label: {
                    Text("@\(entry.username)")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                }
            }

            storyHistoryOriginBadge(entry, isHighlight: isHighlight)
            storyHistoryMetaRow(entry)
            storyHistoryActionsRow(entry)
        }
    }

    private func storyHistoryOriginBadge(_ entry: StoryHistoryEntry, isHighlight: Bool) -> some View {
        let label = isHighlight ? "✨ Destacada: \(entry.highlight_title)" : "⭕ Historia activa"
        let fg: Color = isHighlight ? .yellow : Color.pink.opacity(0.9)
        let bg: Color = isHighlight ? Color.orange.opacity(0.16) : Color.pink.opacity(0.16)
        let border: Color = isHighlight ? Color.orange.opacity(0.35) : Color.pink.opacity(0.35)
        return Text(label)
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(bg)
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(border, lineWidth: 1))
            .cornerRadius(7)
            .lineLimit(1)
    }

    private func storyHistoryMetaRow(_ entry: StoryHistoryEntry) -> some View {
        HStack(spacing: 6) {
            if entry.downloaded {
                Text("📥 Descargada")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.green)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.18))
                    .cornerRadius(6)
            }
            if entry.viewed {
                Text("👁️ Vista")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.purple)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.purple.opacity(0.2))
                    .cornerRadius(6)
            }
            Text(relativeTime(entry.downloaded_at ?? entry.viewed_at))
                .font(.system(size: 10))
                .foregroundColor(.gray)
        }
    }

    private func storyHistoryActionsRow(_ entry: StoryHistoryEntry) -> some View {
        let isDownloading = downloadingIds.contains(entry.id)
        return HStack(spacing: 6) {
            Button {
                openEntryViewer(entry)
            } label: {
                Text("👁️ Ver")
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.1))
                    .foregroundColor(.white)
                    .cornerRadius(8)
            }

            Button {
                downloadHistoryEntry(entry)
            } label: {
                HStack(spacing: 4) {
                    if isDownloading {
                        ProgressView().scaleEffect(0.65).tint(.pink)
                    }
                    Text(entry.downloaded ? "📥 Otra vez" : "📥 Descargar")
                }
                .font(.system(size: 11, weight: .bold))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.pink.opacity(0.22))
                .foregroundColor(.pink)
                .cornerRadius(8)
            }

            Spacer()

            Button {
                api.removeStoryHistoryEntry(id: entry.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
                    .padding(6)
            }
        }
    }

    private func downloadHistoryEntry(_ entry: StoryHistoryEntry) {
        guard !downloadingIds.contains(entry.id) else { return }
        downloadingIds.insert(entry.id)
        let storyItem = StoryItem(
            pk: nil,
            media_type: entry.media_type,
            url: entry.url,
            thumbnail: entry.thumbnail,
            taken_at: entry.taken_at,
            filename: entry.filename
        )
        api.recordStoryHistory(
            item: storyItem,
            username: entry.username,
            profilePic: entry.profile_pic,
            sourceType: entry.source_type,
            highlightTitle: entry.highlight_title,
            highlightId: entry.highlight_id,
            action: "downloaded"
        )
        Task {
            await api.saveMediaToPhotos(item: storyItem)
            downloadingIds.remove(entry.id)
        }
    }

    private func openEntryViewer(_ entry: StoryHistoryEntry) {
        let storyItem = StoryItem(
            pk: nil,
            media_type: entry.media_type,
            url: entry.url,
            thumbnail: entry.thumbnail,
            taken_at: entry.taken_at,
            filename: entry.filename
        )
        let title = (entry.source_type == "highlight" && !entry.highlight_title.isEmpty)
            ? "✨ \(entry.highlight_title) (@\(entry.username))"
            : "@\(entry.username) · Historia"
        innerStorySession = StoryViewerSession(
            items: [storyItem],
            initialIndex: 0,
            title: title,
            username: entry.username,
            profilePic: entry.profile_pic,
            sourceType: entry.source_type,
            highlightTitle: entry.highlight_title,
            highlightId: entry.highlight_id
        )
    }

    private func relativeTime(_ date: Date) -> String {
        let diff = max(0, Int(Date().timeIntervalSince(date)))
        if diff < 60 { return "Ahora" }
        if diff < 3600 { return "Hace \(diff / 60)m" }
        if diff < 86400 { return "Hace \(diff / 3600)h" }
        let df = DateFormatter()
        df.locale = Locale(identifier: "es_MX")
        df.dateFormat = "d MMM"
        return df.string(from: date)
    }
}


// MARK: - Block Blast AAA Disguise View (Drag & Drop nativo, bloques 3D, combos, háptica + buscador 1212)
struct BlockBlastGemStyle: Equatable {
    let top: Color
    let bottom: Color
    let glow: Color
}

struct BlockBlastPiece: Identifiable {
    let id = UUID()
    let shape: [[Int]]
    let style: BlockBlastGemStyle
    var used: Bool = false
}

struct BlockBlastGemCell: View {
    let style: BlockBlastGemStyle
    var cornerRadius: CGFloat = 6

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(
                    LinearGradient(
                        colors: [style.top, style.bottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            // Inner 3D beveled facet
            RoundedRectangle(cornerRadius: max(3, cornerRadius - 2))
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.black.opacity(0.18)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .padding(4)
            // Top glossy specular strip
            VStack {
                Capsule()
                    .fill(Color.white.opacity(0.45))
                    .frame(height: 3)
                    .padding(.horizontal, 6)
                    .padding(.top, 3)
                Spacer()
            }
            // Crisp bevel border
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.6), Color.black.opacity(0.38)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.4
                )
        }
        .shadow(color: Color.black.opacity(0.35), radius: 2, x: 0, y: 2)
    }
}

struct BlockBlastDisguiseView: View {
    let onUnlock: () -> Void

    @State private var searchQuery: String = ""
    @State private var board: [[BlockBlastGemStyle?]] = Array(repeating: Array(repeating: nil, count: 8), count: 8)
    @State private var pieces: [BlockBlastPiece] = []
    @State private var selectedIndex: Int = 0
    @State private var score: Int = 0
    @State private var scoreBump: Bool = false
    @State private var comboCount: Int = 0
    @State private var isGameOver: Bool = false
    @AppStorage("bb_ios_best_score") private var bestScore: Int = 0

    // Drag & drop + preview + blast state
    @State private var boardFrame: CGRect = .zero
    @State private var draggingIndex: Int? = nil
    @State private var dragLocation: CGPoint = .zero
    @State private var hoverAnchor: (row: Int, col: Int)? = nil
    @State private var blastingCells: Set<String> = []
    @State private var calloutTitle: String = ""
    @State private var calloutPoints: String = ""
    @State private var showCallout: Bool = false

    private static let palettes: [BlockBlastGemStyle] = [
        BlockBlastGemStyle(top: Color(red: 1.00, green: 0.39, blue: 0.43), bottom: Color(red: 0.88, green: 0.11, blue: 0.28), glow: .red),
        BlockBlastGemStyle(top: Color(red: 1.00, green: 0.70, blue: 0.28), bottom: Color(red: 0.92, green: 0.35, blue: 0.05), glow: .orange),
        BlockBlastGemStyle(top: Color(red: 0.99, green: 0.88, blue: 0.28), bottom: Color(red: 0.91, green: 0.68, blue: 0.03), glow: .yellow),
        BlockBlastGemStyle(top: Color(red: 0.29, green: 0.87, blue: 0.50), bottom: Color(red: 0.09, green: 0.64, blue: 0.29), glow: .green),
        BlockBlastGemStyle(top: Color(red: 0.22, green: 0.74, blue: 0.97), bottom: Color(red: 0.01, green: 0.52, blue: 0.78), glow: .cyan),
        BlockBlastGemStyle(top: Color(red: 0.75, green: 0.52, blue: 0.99), bottom: Color(red: 0.49, green: 0.23, blue: 0.93), glow: .purple)
    ]

    private static let shapes: [[[Int]]] = [
        [[1]],
        [[1, 1]],
        [[1], [1]],
        [[1, 1, 1]],
        [[1], [1], [1]],
        [[1, 1, 1, 1]],
        [[1], [1], [1], [1]],
        [[1, 1], [1, 1]],
        [[1, 1, 1], [1, 1, 1], [1, 1, 1]],
        [[1, 1, 1], [0, 1, 0]],
        [[0, 1, 0], [1, 1, 1]],
        [[1, 0], [1, 1]],
        [[0, 1], [1, 1]],
        [[1, 1], [1, 0]],
        [[1, 1], [0, 1]],
        [[1, 1, 1], [1, 0, 0]],
        [[1, 1, 1], [0, 0, 1]],
        [[1, 0, 0], [1, 1, 1]],
        [[0, 0, 1], [1, 1, 1]],
        [[1, 1, 0], [0, 1, 1]],
        [[0, 1, 1], [1, 1, 0]]
    ]

    var body: some View {
        ZStack {
            bbBackgroundView

            VStack(spacing: 12) {
                bbTopHeaderView
                bbSearchBarView

                ZStack {
                    bbBoardGridView
                    if showCallout {
                        bbCalloutOverlayView
                    }
                    if isGameOver {
                        bbGameOverOverlayView
                    }
                }

                bbPiecesTrayView
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            // Floating dragged piece above thumb
            if let dIdx = draggingIndex, pieces.indices.contains(dIdx), !pieces[dIdx].used {
                bbFloatingDraggedPiece(pieces[dIdx])
            }
        }
        .coordinateSpace(name: "bbGameSpace")
        .preferredColorScheme(.dark)
        .onAppear {
            if pieces.isEmpty { resetGame() }
        }
    }

    private var bbBackgroundView: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.11, green: 0.24, blue: 0.61),
                    Color(red: 0.07, green: 0.14, blue: 0.40),
                    Color(red: 0.04, green: 0.08, blue: 0.23)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [Color.blue.opacity(0.32), Color.clear],
                center: .topLeading,
                startRadius: 20,
                endRadius: 340
            )
            RadialGradient(
                colors: [Color.purple.opacity(0.22), Color.clear],
                center: .bottomTrailing,
                startRadius: 20,
                endRadius: 340
            )
        }
        .ignoresSafeArea()
    }

    private var bbTopHeaderView: some View {
        HStack {
            HStack(spacing: 6) {
                Text("👑")
                    .font(.system(size: 16))
                Text("\(bestScore)")
                    .font(.system(size: 16, weight: .black, design: .rounded))
                    .foregroundColor(Color(red: 0.99, green: 0.88, blue: 0.28))
                    .monospacedDigit()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color(red: 0.04, green: 0.07, blue: 0.21).opacity(0.72))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.yellow.opacity(0.35), lineWidth: 1))
            .cornerRadius(14)

            Spacer()

            Text("\(score)")
                .font(.system(size: 34, weight: .black, design: .rounded))
                .foregroundColor(scoreBump ? Color(red: 1.0, green: 0.96, blue: 0.64) : .white)
                .monospacedDigit()
                .scaleEffect(scoreBump ? 1.15 : 1.0)
                .animation(.spring(response: 0.22, dampingFraction: 0.55), value: scoreBump)
                .shadow(color: Color.black.opacity(0.45), radius: 6, x: 0, y: 3)

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                resetGame()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Color(red: 0.04, green: 0.07, blue: 0.21).opacity(0.72))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.blue.opacity(0.35), lineWidth: 1))
                    .cornerRadius(12)
            }
        }
    }

    private var bbSearchBarView: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.white.opacity(0.5))
            TextField("Buscar...", text: $searchQuery)
                .foregroundColor(.white)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .onChange(of: searchQuery) { newVal in
                    if newVal.trimmingCharacters(in: .whitespacesAndNewlines) == "1212" {
                        searchQuery = ""
                        onUnlock()
                    }
                }
                .onSubmit {
                    if searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == "1212" {
                        searchQuery = ""
                        onUnlock()
                    }
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color(red: 0.03, green: 0.06, blue: 0.18).opacity(0.82))
        .overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.blue.opacity(0.32), lineWidth: 1))
        .cornerRadius(13)
    }

    private var bbBoardGridView: some View {
        let preview = currentPreviewInfo()
        return VStack(spacing: 4) {
            ForEach(0..<8, id: \.self) { r in
                HStack(spacing: 4) {
                    ForEach(0..<8, id: \.self) { c in
                        bbCellView(row: r, col: c, preview: preview)
                    }
                }
            }
        }
        .padding(8)
        .background(
            LinearGradient(
                colors: [Color(red: 0.04, green: 0.08, blue: 0.23), Color(red: 0.06, green: 0.11, blue: 0.30)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .cornerRadius(20)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color(red: 0.21, green: 0.36, blue: 0.79), lineWidth: 3)
        )
        .shadow(color: Color.black.opacity(0.55), radius: 16, x: 0, y: 10)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { boardFrame = geo.frame(in: .named("bbGameSpace")) }
                    .onChange(of: geo.frame(in: .named("bbGameSpace"))) { newFrame in
                        boardFrame = newFrame
                    }
            }
        )
    }

    private struct PreviewInfo {
        let ghostCells: Set<String>
        let clearRows: Set<Int>
        let clearCols: Set<Int>
        let ghostStyle: BlockBlastGemStyle?
    }

    private func currentPreviewInfo() -> PreviewInfo {
        guard let dIdx = draggingIndex,
              pieces.indices.contains(dIdx),
              let anchor = hoverAnchor else {
            return PreviewInfo(ghostCells: [], clearRows: [], clearCols: [], ghostStyle: nil)
        }
        let shape = pieces[dIdx].shape
        var ghost: Set<String> = []
        for r in 0..<shape.count {
            for c in 0..<shape[r].count where shape[r][c] == 1 {
                ghost.insert("\(anchor.row + r),\(anchor.col + c)")
            }
        }
        var cRows: Set<Int> = []
        var cCols: Set<Int> = []
        for r in 0..<8 {
            if (0..<8).allSatisfy({ board[r][$0] != nil || ghost.contains("\(r),\($0)") }) {
                cRows.insert(r)
            }
        }
        for c in 0..<8 {
            if (0..<8).allSatisfy({ board[$0][c] != nil || ghost.contains("\($0),\(c)") }) {
                cCols.insert(c)
            }
        }
        return PreviewInfo(ghostCells: ghost, clearRows: cRows, clearCols: cCols, ghostStyle: pieces[dIdx].style)
    }

    private func bbCellView(row: Int, col: Int, preview: PreviewInfo) -> some View {
        let key = "\(row),\(col)"
        let filled = board[row][col]
        let isGhost = (filled == nil && preview.ghostCells.contains(key))
        let willClear = (filled != nil || isGhost) && (preview.clearRows.contains(row) || preview.clearCols.contains(col))
        let isBlasting = blastingCells.contains(key)

        return ZStack {
            if let style = filled {
                BlockBlastGemCell(style: style, cornerRadius: 7)
            } else if isGhost, let gStyle = preview.ghostStyle {
                BlockBlastGemCell(style: gStyle, cornerRadius: 7)
                    .opacity(0.48)
                    .scaleEffect(0.95)
            } else {
                RoundedRectangle(cornerRadius: 7)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.08, green: 0.14, blue: 0.35), Color(red: 0.11, green: 0.19, blue: 0.44)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.white.opacity(0.05), lineWidth: 1)
                    )
            }

            if willClear {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.yellow, lineWidth: 2.2)
                    .background(Color.yellow.opacity(0.22).cornerRadius(7))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .scaleEffect(isBlasting ? 0.25 : 1.0)
        .opacity(isBlasting ? 0.0 : 1.0)
        .animation(.easeOut(duration: 0.22), value: isBlasting)
        .onTapGesture {
            _ = placePiece(index: selectedIndex, atRow: row, col: col)
        }
    }

    private var bbPiecesTrayView: some View {
        HStack(spacing: 10) {
            ForEach(pieces.indices, id: \.self) { idx in
                bbPieceSlotView(idx)
            }
        }
    }

    private func bbPieceSlotView(_ idx: Int) -> some View {
        let piece = pieces[idx]
        let isSelected = (idx == selectedIndex && !piece.used)
        let isDraggingThis = (draggingIndex == idx)

        return ZStack {
            RoundedRectangle(cornerRadius: 16)
                .fill(isSelected ? Color.yellow.opacity(0.13) : Color(red: 0.04, green: 0.07, blue: 0.20).opacity(0.72))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(isSelected ? Color.yellow.opacity(0.85) : Color.blue.opacity(0.25), lineWidth: 2)
                )
            if !piece.used {
                VStack(spacing: 3) {
                    ForEach(0..<piece.shape.count, id: \.self) { r in
                        HStack(spacing: 3) {
                            ForEach(0..<piece.shape[r].count, id: \.self) { c in
                                if piece.shape[r][c] == 1 {
                                    BlockBlastGemCell(style: piece.style, cornerRadius: 4)
                                        .frame(width: 17, height: 17)
                                } else {
                                    Color.clear.frame(width: 17, height: 17)
                                }
                            }
                        }
                    }
                }
                .opacity(isDraggingThis ? 0.18 : 1.0)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 98)
        .contentShape(Rectangle())
        .onTapGesture {
            if !piece.used {
                selectedIndex = idx
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("bbGameSpace"))
                .onChanged { val in
                    guard !piece.used else { return }
                    if draggingIndex == nil {
                        selectedIndex = idx
                        draggingIndex = idx
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }
                    dragLocation = val.location
                    updateHoverAnchor(for: piece.shape, at: val.location)
                }
                .onEnded { _ in
                    guard draggingIndex == idx else { return }
                    let dropAnchor = hoverAnchor
                    draggingIndex = nil
                    hoverAnchor = nil
                    if let a = dropAnchor {
                        _ = placePiece(index: idx, atRow: a.row, col: a.col)
                    }
                }
        )
    }

    private func bbFloatingDraggedPiece(_ piece: BlockBlastPiece) -> some View {
        let cellSize = max(24, (boardFrame.width - 16 - 28) / 8)
        return VStack(spacing: 4) {
            ForEach(0..<piece.shape.count, id: \.self) { r in
                HStack(spacing: 4) {
                    ForEach(0..<piece.shape[r].count, id: \.self) { c in
                        if piece.shape[r][c] == 1 {
                            BlockBlastGemCell(style: piece.style, cornerRadius: 7)
                                .frame(width: cellSize, height: cellSize)
                        } else {
                            Color.clear.frame(width: cellSize, height: cellSize)
                        }
                    }
                }
            }
        }
        .shadow(color: Color.black.opacity(0.55), radius: 14, x: 0, y: 10)
        .position(x: dragLocation.x, y: dragLocation.y - 64)
        .allowsHitTesting(false)
    }

    private var bbCalloutOverlayView: some View {
        VStack(spacing: 2) {
            Text(calloutTitle)
                .font(.system(size: 28, weight: .black, design: .rounded))
                .foregroundStyle(
                    LinearGradient(
                        colors: [Color(red: 1.0, green: 0.98, blue: 0.72), Color.yellow, Color.orange],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .shadow(color: .black.opacity(0.8), radius: 8, x: 0, y: 3)
            Text(calloutPoints)
                .font(.system(size: 18, weight: .black, design: .rounded))
                .foregroundColor(.white)
                .shadow(color: .black.opacity(0.8), radius: 6, x: 0, y: 2)
        }
        .transition(.scale.combined(with: .opacity))
        .allowsHitTesting(false)
    }

    private var bbGameOverOverlayView: some View {
        VStack(spacing: 12) {
            Text("NO MORE MOVES")
                .font(.system(size: 24, weight: .black, design: .rounded))
                .foregroundColor(.yellow)
            Text("Puntuación final")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(red: 0.75, green: 0.86, blue: 1.0))
            Text("\(score)")
                .font(.system(size: 38, weight: .black, design: .rounded))
                .foregroundColor(.white)
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                resetGame()
            } label: {
                Text("▶ Jugar de nuevo")
                    .font(.system(size: 16, weight: .black, design: .rounded))
                    .foregroundColor(.white)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 13)
                    .background(
                        LinearGradient(
                            colors: [Color(red: 0.29, green: 0.87, blue: 0.50), Color(red: 0.09, green: 0.64, blue: 0.29)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .cornerRadius(14)
                    .shadow(color: Color.green.opacity(0.45), radius: 10, x: 0, y: 5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.03, green: 0.05, blue: 0.16).opacity(0.88))
        .cornerRadius(20)
    }

    private func updateHoverAnchor(for shape: [[Int]], at point: CGPoint) {
        guard boardFrame.width > 40 else { return }
        let gx = point.x
        let gy = point.y - 64
        let innerX = gx - boardFrame.minX - 8
        let innerY = gy - boardFrame.minY - 8
        let step = (boardFrame.width - 16) / 8.0
        let rows = shape.count
        let cols = shape[0].count
        let c0 = Int(round(innerX / step - Double(cols) / 2.0))
        let r0 = Int(round(innerY / step - Double(rows) / 2.0))
        if canPlace(shape, row: r0, col: c0) {
            hoverAnchor = (r0, c0)
        } else {
            hoverAnchor = nil
        }
    }

    private func refillPieces() {
        pieces = (0..<3).map { _ in
            BlockBlastPiece(
                shape: Self.shapes.randomElement() ?? [[1]],
                style: Self.palettes.randomElement() ?? Self.palettes[0],
                used: false
            )
        }
        selectedIndex = 0
    }

    private func resetGame() {
        board = Array(repeating: Array(repeating: nil, count: 8), count: 8)
        score = 0
        comboCount = 0
        isGameOver = false
        blastingCells.removeAll()
        draggingIndex = nil
        hoverAnchor = nil
        refillPieces()
    }

    private func canPlace(_ shape: [[Int]], row: Int, col: Int) -> Bool {
        for r in 0..<shape.count {
            for c in 0..<shape[r].count where shape[r][c] == 1 {
                let rr = row + r
                let cc = col + c
                if rr < 0 || rr >= 8 || cc < 0 || cc >= 8 || board[rr][cc] != nil {
                    return false
                }
            }
        }
        return true
    }

    private func hasAnyValidMove() -> Bool {
        for p in pieces where !p.used {
            for r in 0..<8 {
                for c in 0..<8 {
                    if canPlace(p.shape, row: r, col: c) { return true }
                }
            }
        }
        return false
    }

    private func triggerCallout(title: String, pts: String) {
        calloutTitle = title
        calloutPoints = pts
        withAnimation(.spring(response: 0.28, dampingFraction: 0.65)) {
            showCallout = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) {
            withAnimation(.easeOut(duration: 0.25)) {
                showCallout = false
            }
        }
    }

    private func placePiece(index: Int, atRow row: Int, col: Int) -> Bool {
        guard pieces.indices.contains(index), !pieces[index].used else { return false }
        let piece = pieces[index]
        guard canPlace(piece.shape, row: row, col: col) else { return false }

        var placed = 0
        for r in 0..<piece.shape.count {
            for c in 0..<piece.shape[r].count where piece.shape[r][c] == 1 {
                board[row + r][col + c] = piece.style
                placed += 1
            }
        }
        pieces[index].used = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        var fullRows: [Int] = []
        var fullCols: [Int] = []
        for r in 0..<8 {
            if board[r].allSatisfy({ $0 != nil }) { fullRows.append(r) }
        }
        for c in 0..<8 {
            if (0..<8).allSatisfy({ board[$0][c] != nil }) { fullCols.append(c) }
        }
        let lines = fullRows.count + fullCols.count
        var gained = placed * 10

        if lines > 0 {
            comboCount += 1
            let bonus = lines * 100 * comboCount + (lines >= 2 ? lines * 50 : 0)
            gained += bonus
            UINotificationFeedbackGenerator().notificationOccurred(.success)

            var toBlast: Set<String> = []
            for r in fullRows { for c in 0..<8 { toBlast.insert("\(r),\(c)") } }
            for c in fullCols { for r in 0..<8 { toBlast.insert("\(r),\(c)") } }
            blastingCells = toBlast

            let praises = ["GREAT!", "EXCELLENT!", "AMAZING!", "UNBELIEVABLE!"]
            let title = comboCount >= 2 ? "COMBO x\(comboCount)!" : praises[min(lines - 1, praises.count - 1)]
            triggerCallout(title: title, pts: "+\(gained)")

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                for r in fullRows { for c in 0..<8 { board[r][c] = nil } }
                for c in fullCols { for r in 0..<8 { board[r][c] = nil } }
                blastingCells.removeAll()
                finalizeTurn()
            }
        } else {
            comboCount = 0
            finalizeTurn()
        }

        score += gained
        if score > bestScore { bestScore = score }
        scoreBump = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { scoreBump = false }
        return true
    }

    private func finalizeTurn() {
        if pieces.allSatisfy({ $0.used }) {
            refillPieces()
        } else if let next = pieces.firstIndex(where: { !$0.used }) {
            selectedIndex = next
        }
        if !hasAnyValidMove() {
            isGameOver = true
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }
}
