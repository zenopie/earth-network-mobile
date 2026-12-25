import EarthCore
import SwiftUI

/// The Apps tab inside Earth Wallet — a refined, zero-clutter launcher and `window.earth`
/// browser for Earth Network web apps.
struct AppsScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @State private var urlInput: String = ""
    @FocusState private var searchFocused: Bool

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
                ecosystemSection
                if !perms.recents.isEmpty {
                    recentsSection(perms.recents)
                }
                let walletGrants = perms.grants(for: model.address)
                if !walletGrants.isEmpty {
                    connectedSitesSection(walletGrants)
                }
            }
            .padding(.horizontal, theme.space.gutter)
            .padding(.top, theme.space.x12)
            .padding(.bottom, theme.space.x32)
        }
        .background(theme.colors.bgPrimary)
        .scrollDismissesKeyboard(.interactively)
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

            TextField("Enter app URL (e.g. erth.network)", text: $urlInput)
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
                    let autoApprovals = WebAppPermissions.shared.activeAutoApprovals(for: model.address, origin: grant.origin)
                    VStack(alignment: .leading, spacing: 8) {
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
                                WebAppPermissions.shared.revoke(walletID: model.address, origin: grant.origin)
                            }
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(theme.colors.textError)
                            .buttonStyle(.plain)
                        }

                        ForEach(autoApprovals) { entry in
                            let hoursLeft = max(1, Int(ceil(entry.expiresAt.timeIntervalSinceNow / 3600)))
                            HStack(spacing: 6) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(theme.colors.accentInk)
                                Text("Auto-approve \(entry.shortContract) · \(hoursLeft)h left")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(theme.colors.textSecondary)
                                    .lineLimit(1)
                                Spacer()
                                Button("Revoke") {
                                    WebAppPermissions.shared.revokeContractAutoApprove(
                                        walletID: model.address,
                                        origin: grant.origin,
                                        contract: entry.contract
                                    )
                                }
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(theme.colors.textError)
                                .buttonStyle(.plain)
                            }
                            .padding(.leading, 17)
                        }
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
        model.openWebApp(url)
    }

    private func open(_ raw: String) {
        guard let url = Self.normalizeURL(raw) else { return }
        searchFocused = false
        model.openWebApp(url)
    }

    static func normalizeURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let lower = trimmed.lowercased()
        let candidate: String
        if lower.hasPrefix("https://") {
            candidate = trimmed
        } else if lower.hasPrefix("http://") {
            #if DEBUG
            if let parsed = URL(string: trimmed),
               let parsedHost = parsed.host?.lowercased(),
               parsedHost == "localhost" || parsedHost == "127.0.0.1" {
                candidate = trimmed
            } else {
                candidate = "https://" + trimmed.dropFirst("http://".count)
            }
            #else
            candidate = "https://" + trimmed.dropFirst("http://".count)
            #endif
        } else if trimmed.contains("://") {
            return nil
        } else {
            candidate = "https://" + trimmed
        }
        guard let url = URL(string: candidate),
              let host = url.host?.lowercased(), !host.isEmpty,
              host.contains(".") || host == "localhost" else {
            return nil
        }
        #if os(iOS)
        guard WebAppBridgeHandler.safeOrigin(of: url) != nil else { return nil }
        #endif
        return url
    }
}
