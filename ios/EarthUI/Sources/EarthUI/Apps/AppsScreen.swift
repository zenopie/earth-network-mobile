import EarthCore
import SwiftUI

/// The Apps tab inside Earth Wallet — a refined, zero-clutter launcher and `window.earth`
/// browser for Earth Network apps (starting with `zoo.casino` and `erth.network`).
struct AppsScreen: View {
    @Environment(\.earth) private var theme
    @State private var urlInput: String = ""
    @State private var activeURL: IdentifiableURL? = nil
    @FocusState private var searchFocused: Bool

    private struct IdentifiableURL: Identifiable {
        let id = UUID()
        let url: URL
    }

    private struct DirectoryApp: Identifiable {
        let id: String
        let name: String
        let subtitle: String
        let domain: String
        let urlString: String
        let icon: String
    }

    private let ecosystemApps: [DirectoryApp] = [
        DirectoryApp(
            id: "erth-portal",
            name: "Earth Network",
            subtitle: "Protocol explorer, stats & docs",
            domain: "erth.network",
            urlString: "https://erth.network",
            icon: "globe.americas.fill"
        ),
    ]

    var body: some View {
        let perms = WebAppPermissions.shared

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: theme.space.x20) {
                urlSearchBar
                featuredZooCasinoCard
                ecosystemSection
                if !perms.recents.isEmpty {
                    recentsSection(perms.recents)
                }
                if !perms.grants.isEmpty {
                    connectedSitesSection(perms.grants)
                }
            }
            .padding(.horizontal, theme.space.gutter)
            .padding(.top, theme.space.x12)
            .padding(.bottom, theme.space.x32)
        }
        .background(theme.colors.bgPrimary)
        .scrollDismissesKeyboard(.interactively)
        .fullScreenCover(item: $activeURL) { target in
            InWalletBrowserView(initialURL: target.url) {
                activeURL = nil
            }
        }
        #if targetEnvironment(simulator)
        .task {
            if let raw = UserDefaults.standard.string(forKey: "demoAppURL"), !raw.isEmpty {
                open(raw)
            }
        }
        #endif
    }

    // MARK: - Compact Safari-Style URL Pill

    private var urlSearchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.colors.textTertiary)

            TextField("Enter app URL (e.g. zoo.erth.network)", text: $urlInput)
                .focused($searchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .font(EarthType.body)
                .foregroundStyle(theme.colors.textPrimary)
                .onSubmit { openInputURL() }

            if !urlInput.isEmpty {
                Button {
                    urlInput = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(theme.colors.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(theme.colors.bgSecondary, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(searchFocused ? theme.colors.accentBorder : theme.colors.strokeSecondary, lineWidth: 1)
        )
    }

    // MARK: - Featured App Hero Card: Zoo Casino

    private var featuredZooCasinoCard: some View {
        Button {
            open("https://zoo.erth.network")
        } label: {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.05, green: 0.14, blue: 0.11),
                                Color(red: 0.08, green: 0.22, blue: 0.17),
                                Color(red: 0.04, green: 0.10, blue: 0.08),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center) {
                        HStack(spacing: 8) {
                            Image(systemName: "crown.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color(red: 0.87, green: 0.72, blue: 0.36))
                            Text("FEATURED APP")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(1.6)
                                .foregroundStyle(Color(red: 0.87, green: 0.72, blue: 0.36))
                        }

                        Spacer()

                        Text("zoo.erth.network")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.65))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.10), in: Capsule())
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Zoo Casino")
                            .font(.system(size: 26, weight: .semibold, design: .serif))
                            .foregroundStyle(Color(red: 0.96, green: 0.94, blue: 0.89))

                        Text("Private weekly ANML lottery powered by Earth zero-knowledge personhood proofs.")
                            .font(.system(size: 13.5))
                            .foregroundStyle(Color.white.opacity(0.74))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 8) {
                        Text("Open App")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(red: 0.05, green: 0.12, blue: 0.09))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.91, green: 0.78, blue: 0.45),
                                        Color(red: 0.78, green: 0.61, blue: 0.25),
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                in: Capsule()
                            )

                        Spacer()

                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 11))
                            Text("Anonymous")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(Color(red: 0.44, green: 0.85, blue: 0.64))
                    }
                    .padding(.top, 2)
                }
                .padding(20)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color(red: 0.83, green: 0.65, blue: 0.28).opacity(0.35), lineWidth: 0.8)
            )
            .shadow(color: Color.black.opacity(0.12), radius: 14, y: 6)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Ecosystem Directory

    private var ecosystemSection: some View {
        VStack(alignment: .leading, spacing: theme.space.x8) {
            Text("EARTH ECOSYSTEM")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(theme.colors.textTertiary)

            EarthCard {
                ForEach(Array(ecosystemApps.enumerated()), id: \.element.id) { idx, app in
                    if idx > 0 { Divider() }
                    Button {
                        open(app.urlString)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: app.icon)
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(theme.colors.accentInk)
                                .frame(width: 38, height: 38)
                                .background(theme.colors.accentTint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name)
                                    .font(EarthType.title)
                                    .foregroundStyle(theme.colors.textPrimary)
                                Text(app.subtitle)
                                    .font(EarthType.bodySmall)
                                    .foregroundStyle(theme.colors.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.colors.textTertiary)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Recent Sites

    private func recentsSection(_ recents: [WebAppPermissions.RecentSite]) -> some View {
        VStack(alignment: .leading, spacing: theme.space.x8) {
            Text("RECENT")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(theme.colors.textTertiary)

            EarthCard {
                ForEach(Array(recents.prefix(5).enumerated()), id: \.element.id) { idx, site in
                    if idx > 0 { Divider() }
                    HStack(spacing: 12) {
                        Button {
                            open(site.urlString)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock")
                                    .font(.system(size: 13))
                                    .foregroundStyle(theme.colors.textTertiary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(site.title)
                                        .font(EarthType.title)
                                        .foregroundStyle(theme.colors.textPrimary)
                                        .lineLimit(1)
                                    Text(site.host)
                                        .font(EarthType.bodySmall)
                                        .foregroundStyle(theme.colors.textTertiary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)

                        Button {
                            WebAppPermissions.shared.removeRecent(urlString: site.urlString)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(theme.colors.textTertiary)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Connected Sites

    private func connectedSitesSection(_ grants: [WebAppPermissions.SiteGrant]) -> some View {
        VStack(alignment: .leading, spacing: theme.space.x8) {
            Text("CONNECTED SITES")
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.1)
                .foregroundStyle(theme.colors.textTertiary)

            EarthCard {
                ForEach(Array(grants.enumerated()), id: \.element.id) { idx, grant in
                    if idx > 0 { Divider() }
                    HStack(spacing: 10) {
                        Circle()
                            .fill(theme.colors.accentLive)
                            .frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(grant.host)
                                .font(EarthType.title)
                                .foregroundStyle(theme.colors.textPrimary)
                            Text(grant.scope.label)
                                .font(EarthType.bodySmall)
                                .foregroundStyle(theme.colors.textTertiary)
                        }
                        Spacer()
                        Button("Disconnect") {
                            WebAppPermissions.shared.revoke(origin: grant.origin)
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.colors.textError)
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func openInputURL() {
        guard let url = Self.normalizeURL(urlInput) else { return }
        searchFocused = false
        urlInput = ""
        activeURL = IdentifiableURL(url: url)
    }

    private func open(_ raw: String) {
        guard let url = Self.normalizeURL(raw) else { return }
        searchFocused = false
        activeURL = IdentifiableURL(url: url)
    }

    static func normalizeURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let candidate: String
        if trimmed.lowercased().hasPrefix("https://") {
            candidate = trimmed
        } else if trimmed.lowercased().hasPrefix("http://") {
            #if DEBUG
            if trimmed.lowercased().hasPrefix("http://localhost") || trimmed.lowercased().hasPrefix("http://127.0.0.1") {
                candidate = trimmed
            } else {
                candidate = "https://" + trimmed.dropFirst("http://".count)
            }
            #else
            candidate = "https://" + trimmed.dropFirst("http://".count)
            #endif
        } else {
            candidate = "https://" + trimmed
        }
        guard let url = URL(string: candidate),
              let host = url.host, !host.isEmpty, host.contains(".") || host == "localhost" else {
            return nil
        }
        return url
    }
}
