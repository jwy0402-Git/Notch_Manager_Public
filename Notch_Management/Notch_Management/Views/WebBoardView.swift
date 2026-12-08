import SwiftUI
import WebKit
import Network

// MARK: - WebSite

struct WebSite: Identifiable, Codable, Equatable {
    var id        = UUID()
    var name      : String
    var urlString : String
    var icon      : String
    var storeUUID : UUID

    var url: URL { URL(string: urlString) ?? URL(string: "about:blank")! }

    static let defaultSites: [WebSite] = [
        WebSite(name: "YouTube",
                urlString:  "https://m.youtube.com",
                icon:       "play.rectangle.fill",
                storeUUID:  UUID(uuidString: "A1000001-0000-0000-0000-000000000001")!),
        WebSite(name: "YouTube Music",
                urlString:  "https://music.youtube.com",
                icon:       "music.note",
                storeUUID:  UUID(uuidString: "A1000001-0000-0000-0000-000000000002")!),
    ]
}

// MARK: - WebBoardView

struct WebBoardView: View {

    @ObservedObject var controller: NotchWindowController

    @State private var sites             : [WebSite] = []
    @State private var selectedSiteIndex : Int        = 0
    @State private var showAddSheet      : Bool       = false
    @State private var editingSite       : WebSite?   = nil

    private let sitesKey = "webSites_v1"

    var body: some View {
        VStack(spacing: 0) {
            siteTabBar

            if sites.isEmpty {
                emptyState
            } else {
                ZStack {
                    ForEach(Array(sites.enumerated()), id: \.element.id) { index, site in
                        WebViewContainer(site: site)
                            .opacity(selectedSiteIndex == index ? 1 : 0)
                            .allowsHitTesting(selectedSiteIndex == index)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { loadSites() }
        .sheet(isPresented: $showAddSheet) {
            WebSiteSheet { newSite in addSite(newSite) }
        }
        .sheet(item: $editingSite) { site in
            WebSiteSheet(editingSite: site) { updated in updateSite(updated) }
        }
    }

    // MARK: - 빈 상태

    private var emptyState: some View {
        EmptyStateView(
            icon: "globe",
            title: "웹 보드",
            subtitle: "자주 쓰는 웹 바로가기를 추가하면\n앱 안에서 빠르게 열 수 있습니다.",
            actionLabel: "웹 바로가기 추가",
            action: { showAddSheet = true }
        )
    }

    // MARK: - 탭 바

    private var siteTabBar: some View {
        HStack(spacing: 0) {
            // 탭 목록 (스크롤 가능)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(sites.indices, id: \.self) { index in
                        Button { selectedSiteIndex = index } label: {
                            HStack(spacing: 6) {
                                Image(systemName: sites[index].icon)
                                    .font(DS.Typography.labelMicro)
                                Text(sites[index].name)
                                    .font(DS.Typography.tabLabel)
                            }
                            .foregroundStyle(selectedSiteIndex == index
                                             ? DS.Color.primary : DS.Color.tertiary)
                            .padding(.vertical, 6)
                            .padding(.horizontal, DS.Spacing.m)
                            .background(
                                RoundedRectangle(cornerRadius: DS.Radius.icon, style: .continuous)
                                    .fill(selectedSiteIndex == index
                                          ? DS.Color.surfaceSelected : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                        .animation(DS.Animation.interactive, value: selectedSiteIndex)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            // ── 우측 액션 버튼: 추가 / 수정 / 삭제 ──────────────────────
            HStack(spacing: 8) {
                Button { showAddSheet = true } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(DS.Color.secondary)
                }
                .buttonStyle(.plain)
                .help("새 바로가기 추가")

                if !sites.isEmpty {
                    Button {
                        if sites.indices.contains(selectedSiteIndex) {
                            editingSite = sites[selectedSiteIndex]
                        }
                    } label: {
                        Image(systemName: "pencil.circle")
                            .font(.system(size: 14))
                            .foregroundColor(DS.Color.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("현재 바로가기 수정")

                    Button { deleteCurrent() } label: {
                        Image(systemName: "trash")
                            .font(DS.Typography.tabIcon)
                            .foregroundColor(DS.Color.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("현재 바로가기 삭제")
                }
            }
            .padding(.trailing, 12)
        }
        .background(Color.black.opacity(0.2))
    }

    // MARK: - CRUD

    private func addSite(_ site: WebSite) {
        sites.append(site)
        selectedSiteIndex = sites.count - 1
        saveSites()
    }

    private func updateSite(_ updated: WebSite) {
        guard let idx = sites.firstIndex(where: { $0.id == updated.id }) else { return }
        sites[idx] = updated
        saveSites()
    }

    private func deleteCurrent() {
        guard sites.indices.contains(selectedSiteIndex) else { return }
        sites.remove(at: selectedSiteIndex)
        if !sites.isEmpty {
            selectedSiteIndex = max(0, min(selectedSiteIndex, sites.count - 1))
        }
        saveSites()
    }

    // MARK: - 영속성

    private func saveSites() {
        guard let data = try? JSONEncoder().encode(sites) else { return }
        UserDefaults.standard.set(data, forKey: sitesKey)
    }

    private func loadSites() {
        if let data  = UserDefaults.standard.data(forKey: sitesKey),
           let saved = try? JSONDecoder().decode([WebSite].self, from: data) {
            sites = saved
        } else {
            sites = WebSite.defaultSites
            saveSites()
        }
    }
}

// MARK: - WebSiteSheet

struct WebSiteSheet: View {
    var editingSite: WebSite? = nil
    var onSave: (WebSite) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name      = ""
    @State private var urlString = "https://"
    @State private var icon      = "globe"

    private let iconOptions: [(String, String)] = [
        ("globe",               "웹"),
        ("play.rectangle.fill", "동영상"),
        ("music.note",          "음악"),
        ("newspaper.fill",      "뉴스"),
        ("book.fill",           "읽기"),
        ("cart.fill",           "쇼핑"),
        ("message.fill",        "메시지"),
        ("envelope.fill",       "이메일"),
        ("magnifyingglass",     "검색"),
        ("photo.fill",          "사진"),
        ("gamecontroller.fill", "게임"),
        ("chart.bar.fill",      "차트"),
    ]

    private var isValidURL: Bool {
        guard let u = URL(string: urlString) else { return false }
        return u.scheme == "https" || u.scheme == "http"
    }
    private var canSave: Bool {
        isValidURL && !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.secondary.opacity(0.35))
                .frame(width: 32, height: 4)
                .padding(.top, 10).padding(.bottom, 14)

            Text(editingSite == nil ? "웹 바로가기 추가" : "바로가기 수정")
                .font(.system(size: 15, weight: .semibold))
                .padding(.bottom, 16)

            // 이름
            HStack {
                Text("이름")
                    .font(DS.Typography.labelMicro).foregroundColor(.secondary)
                    .frame(width: 36, alignment: .trailing)
                TextField("표시 이름", text: $name).textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, 24).padding(.bottom, 10)

            // URL
            HStack {
                Text("URL")
                    .font(DS.Typography.labelMicro).foregroundColor(.secondary)
                    .frame(width: 36, alignment: .trailing)
                TextField("https://", text: $urlString).textFieldStyle(.roundedBorder)
            }
            .padding(.horizontal, 24).padding(.bottom, 14)

            // 아이콘 선택
            VStack(alignment: .leading, spacing: 8) {
                Text("아이콘")
                    .font(DS.Typography.labelMicro).foregroundColor(.secondary)
                    .padding(.leading, 62)
                LazyVGrid(
                    columns: Array(repeating: GridItem(.fixed(48), spacing: 6), count: 6),
                    spacing: 6
                ) {
                    ForEach(iconOptions, id: \.0) { opt in
                        Button { icon = opt.0 } label: {
                            VStack(spacing: 3) {
                                Image(systemName: opt.0).font(.system(size: 17))
                                Text(opt.1).font(.system(size: 8))
                            }
                            .frame(width: 44, height: 44)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(icon == opt.0
                                          ? Color.accentColor.opacity(0.25)
                                          : Color.secondary.opacity(0.1))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(icon == opt.0
                                                    ? Color.accentColor : Color.clear,
                                                    lineWidth: 1.5)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)
            }
            .padding(.bottom, 14)

            Divider().padding(.horizontal, 16)

            HStack(spacing: 12) {
                Button("취소") { dismiss() }.buttonStyle(.bordered)
                Button(editingSite == nil ? "추가" : "저장") {
                    var site = editingSite ?? WebSite(
                        name: "", urlString: "", icon: "globe", storeUUID: UUID()
                    )
                    site.name      = name.trimmingCharacters(in: .whitespaces)
                    site.urlString = urlString.trimmingCharacters(in: .whitespaces)
                    site.icon      = icon
                    onSave(site)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
            }
            .padding(.vertical, 16)
        }
        .frame(width: 340)
        .onAppear {
            guard let s = editingSite else { return }
            name      = s.name
            urlString = s.urlString
            icon      = s.icon
        }
    }
}

// MARK: - WebViewContainer

struct WebViewContainer: NSViewRepresentable {
    let site: WebSite

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()

        // ── 사이트별 독립 persistent 데이터 스토어 ──────────────────────
        if #available(macOS 14.0, *) {
            config.websiteDataStore = WKWebsiteDataStore(forIdentifier: site.storeUUID)
        } else {
            config.websiteDataStore = .default()
        }

        // ── 데스크탑 User-Agent ────────────────────────────────────────
        config.applicationNameForUserAgent =
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) " +
            "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

        // ── 미디어 자동재생 ────────────────────────────────────────────
        config.mediaTypesRequiringUserActionForPlayback = []

        // ── Page Visibility 오버라이드 — 패널 비활성 시에도 재생 유지 ──
        let visibilityJS = """
        (function() {
            Object.defineProperty(document, 'hidden', {
                configurable: true, get: () => false
            });
            Object.defineProperty(document, 'visibilityState', {
                configurable: true, get: () => 'visible'
            });
            const _dispatch = document.dispatchEvent.bind(document);
            document.dispatchEvent = function(e) {
                if (e.type === 'visibilitychange') return true;
                return _dispatch(e);
            };
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: visibilityJS,
                         injectionTime: .atDocumentStart,
                         forMainFrameOnly: false)
        )

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = context.coordinator
        webView.navigationDelegate = context.coordinator
        webView.allowsMagnification = false
        context.coordinator.loadedURLString = site.urlString
        context.coordinator.load(webView: webView, url: site.url)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            webView.window?.makeFirstResponder(webView)
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        guard context.coordinator.loadedURLString != site.urlString else { return }
        context.coordinator.loadedURLString = site.urlString
        context.coordinator.load(webView: nsView, url: site.url)
    }

    // MARK: - Coordinator

    class Coordinator: NSObject, WKUIDelegate, WKNavigationDelegate {
        var loadedURLString: String = ""
        weak var webView: WKWebView?

        private let monitor = NWPathMonitor()
        private let monitorQ = DispatchQueue(label: "nw.webview.monitor", qos: .utility)
        private var monitorStarted = false
        private var currentURL: URL?
        private var needsLoad = false

        func load(webView: WKWebView, url: URL) {
            self.webView = webView
            currentURL = url
            needsLoad = true
            guard !monitorStarted else {
                if monitor.currentPath.status == .satisfied { performLoad() }
                return
            }
            monitorStarted = true
            monitor.pathUpdateHandler = { [weak self] path in
                guard let self, self.needsLoad, path.status == .satisfied else { return }
                DispatchQueue.main.async { self.performLoad() }
            }
            monitor.start(queue: monitorQ)
        }

        private func performLoad() {
            guard needsLoad, let url = currentURL, let wv = webView else { return }
            needsLoad = false
            wv.load(URLRequest(url: url))
        }

        // WKNavigationDelegate — 로드 실패 시 네트워크 회복 후 자동 재시도
        func webView(_ webView: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError _: Error) {
            needsLoad = true
        }

        func webView(_ webView: WKWebView, didFail _: WKNavigation!, withError _: Error) {
            needsLoad = true
        }

        func webView(_ webView: WKWebView, didFinish _: WKNavigation!) {
            needsLoad = false
        }

        // WKUIDelegate — 팝업/새 창 요청을 현재 탭에서 처리
        func webView(_ webView: WKWebView,
                     createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }
    }
}
