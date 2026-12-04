import SwiftUI

struct DVRSettingsView: View {
    @Binding var address: String
    @State private var draft = ""
    @State private var checking = false
    @State private var matches: [DVRDiscovery.Match] = []
    @State private var message: String?

    @State private var details = DVRSettingsDetails()

    private var host: String? {
        TabloClient.isPrivateIPv4(address) ? address : TabloClient.buildHost
    }

    var body: some View {
        NavigationStack {
            List {
                if host != nil {
                    storageSection
                    generalSection
                    schedulingSection
                    guideSection
                    aboutSection
                }
                connectionSection
            }
            .navigationTitle("Settings")
            #if os(iOS)
            .tabloList()
            #else
            .background(TabloStyle.background.ignoresSafeArea())
            #endif
            .task(id: host) { await refreshDetails() }
            .onAppear { draft = host ?? "" }
        }
    }

    private var connectionSection: some View {
        Section("DVR Connection") {
            Button("Find a Tablo") { Task { await discover() } }
                .disabled(checking)

            ForEach(matches) { match in
                Button("\(match.name) · \(match.host)") {
                    use(host: match.host, name: match.name)
                }
                .disabled(checking)
            }

            TextField("DVR address", text: $draft)
                #if os(iOS)
                .keyboardType(.decimalPad)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .disabled(checking)
            Button("Connect") { Task { await connect() } }
                .disabled(checking || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if checking { ProgressView("Checking DVR…") }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
    }

    private var storageSection: some View {
        Section("Storage") {
            if let drives = details.drives {
                if drives.isEmpty {
                    Text("No connected drives").foregroundStyle(.secondary)
                }
                ForEach(Array(drives.enumerated()), id: \.offset) { _, drive in
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent(drive.name, value: drive.capacity)
                        if let used = drive.usage, let free = drive.free {
                            ProgressView(value: Double(used), total: max(1, Double(used) + Double(free)))
                                .tint(TabloStyle.accent)
                                .accessibilityLabel("Storage used")
                            LabeledContent("\(DVRSettingsDetails.bytes(used)) Used",
                                           value: "\(DVRSettingsDetails.bytes(free)) Remaining")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Text("Storage information unavailable").foregroundStyle(.secondary)
            }
            LabeledContent("Auto-Delete Recordings", value: onOff(details.preferences?.autoDeleteRecordings))
        }
    }

    private var generalSection: some View {
        Section("General") {
            LabeledContent("LED", value: details.preferences?.led?.capitalized ?? "Unavailable")
            LabeledContent("Recording Quality", value: details.recordingQuality ?? "Unavailable")
            LabeledContent("Live TV Quality", value: details.liveQuality ?? "Unavailable")
            LabeledContent("Surround Sound", value: onOff(details.preferences?.audio.map { $0 == "ac3" }))
            LabeledContent("Fast Live TV Startup", value: onOff(details.preferences?.fastLiveStartup))
            LabeledContent("Commercial Skip Detection", value: details.preferences?.commercialSkip?.capitalized ?? "Unavailable")
        }
    }

    private var schedulingSection: some View {
        Section("Scheduling") {
            LabeledContent("Don’t Record Duplicates", value: onOff(details.preferences?.excludeDuplicates))
            LabeledContent("Extend Live Recordings", value: onOff(details.preferences?.extendLiveRecordings))
        }
    }

    private func onOff(_ value: Bool?) -> String {
        guard let value else { return "Unavailable" }
        return value ? "On" : "Off"
    }

    private var guideSection: some View {
        Section("Guide") {
            LabeledContent("Last Updated", value: details.guide?.updated?.formatted(date: .abbreviated, time: .shortened) ?? "Unavailable")
            LabeledContent("Location", value: details.location?.location?.name ?? "Unavailable")
            if let channels = details.channels, !channels.isEmpty {
                NavigationLink {
                    List(channels) { channel in
                        Text(channel.title)
                    }
                    .navigationTitle("Channel Lineup")
                    #if os(iOS)
                    .tabloList()
                    #endif
                } label: {
                    LabeledContent("Channel Lineup", value: "\(channels.count) Channels")
                }
            } else {
                LabeledContent("Channel Lineup", value: details.channels == nil ? "Unavailable" : "0 Channels")
            }
            Button("Refresh DVR Information") { Task { await refreshDetails() } }
                .disabled(loadingDetails)
            if loadingDetails { ProgressView("Reading DVR…") }
        }
    }

    private var aboutSection: some View {
        Section("About") {
            if let identity = details.identity {
                LabeledContent("Name", value: identity.name)
                if let model = identity.model?.name { LabeledContent("Model", value: model) }
                if let firmware = identity.version { LabeledContent("Tablo Firmware", value: firmware) }
                if let serial = identity.serialNumber {
                    LabeledContent("Tablo Serial Number", value: serial)
                }
            }
            LabeledContent("App", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unavailable")
            LabeledContent("Tablo IP Address", value: host ?? "Unavailable")
            if let dataCollection = details.preferences?.dataCollection {
                LabeledContent("Viewing Data", value: onOff(dataCollection))
            }
        }
    }

    @State private var loadingDetails = false

    private func refreshDetails() async {
        guard let host else { return }
        loadingDetails = true
        let snapshot = await DVRSettingsDetails.load(host: host)
        guard !Task.isCancelled, self.host == host else { return }
        details = snapshot
        loadingDetails = false
    }

    private func discover() async {
        guard !checking else { return }
        checking = true
        message = nil
        matches = []
        defer { checking = false }

        do {
            let found = try await DVRDiscovery.find()
            if found.count == 1, let match = found.first {
                use(host: match.host, name: match.name)
            } else if found.isEmpty {
                message = "No Tablo was verified on this network. You can still enter its address below."
            } else {
                matches = found
            }
        } catch {
            message = "Tablo discovery is unavailable. Enter the DVR’s address below."
        }
    }

    private func connect() async {
        guard !checking else { return }
        let host = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TabloClient.isPrivateIPv4(host) else {
            message = "Use a private IPv4 address such as 192.168.0.25."
            return
        }
        checking = true
        matches = []
        message = nil
        defer { checking = false }

        do {
            let device = try await DVRIdentity.check(host)
            use(host: host, name: device.name)
        } catch {
            message = "Couldn’t reach a legacy Tablo at that address. Check the address and your local network."
        }
    }

    private func use(host: String, name: String) {
        address = host
        draft = host
        matches = []
        message = "Connected to \(name)."
    }
}


private struct DVRSettingsDetails {
    struct Drive: Decodable {
        let connected: Bool
        let name: String
        let size: Int64?
        let usage: Int64?
        let free: Int64?

        var capacity: String { size.map(DVRSettingsDetails.bytes) ?? "Unavailable" }
    }

    struct Guide: Decodable {
        let lastUpdate: String?

        var updated: Date? { lastUpdate.flatMap { ISO8601DateFormatter().date(from: $0) } }
    }

    struct Location: Decodable {
        struct Place: Decodable { let name: String? }
        let location: Place?
    }

    struct Preferences: Decodable {
        let led: String?
        let recordingQuality: String?
        let livetvQuality: String?
        let audio: String?
        let fastLiveStartup: Bool?
        let commercialSkip: String?
        let autoDeleteRecordings: Bool?
        let excludeDuplicates: Bool?
        let extendLiveRecordings: Bool?
        let dataCollection: Bool?
    }

    private struct Quality: Decodable { let name: String }

    var identity: DVRIdentity?
    var drives: [Drive]?
    var guide: Guide?
    var location: Location?
    var channels: [Entry]?
    var preferences: Preferences?
    var recordingQuality: String?
    var liveQuality: String?

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .decimal)
    }

    static func load(host: String) async -> Self {
        let client = TabloClient(host: host)
        async let identity = try? DVRIdentity.check(host)
        async let drives: [Drive]? = try? client.fetch("/server/harddrives", timeout: 7)
        async let guide: Guide? = try? client.fetch("/server/guide/status", timeout: 7)
        async let location: Location? = try? client.fetch("/server/location", timeout: 7)
        async let channels = loadChannels(client)
        async let settings: Preferences? = try? client.fetch("/settings/info", timeout: 7)
        let preferences = await settings
        async let recordingQuality = qualityName(preferences?.recordingQuality, client: client)
        async let liveQuality = qualityName(preferences?.livetvQuality, client: client)
        return await Self(identity: identity, drives: drives?.filter(\.connected),
                          guide: guide, location: location, channels: channels,
                          preferences: preferences, recordingQuality: recordingQuality, liveQuality: liveQuality)
    }

    private static func qualityName(_ path: String?, client: TabloClient) async -> String? {
        guard let path, path.wholeMatch(of: /\/settings\/recording_qualities\/[0-9]+/) != nil else { return nil }
        let quality: Quality? = try? await client.fetch(path, timeout: 7)
        return quality?.name
    }

    private static func loadChannels(_ client: TabloClient) async -> [Entry]? {
        guard let paths: [String] = try? await client.fetch("/guide/channels", timeout: 7) else { return nil }
        var channels: [Entry] = []
        for offset in stride(from: 0, to: paths.count, by: 20) {
            let page = Array(paths[offset..<min(offset + 20, paths.count)])
            guard let entries: [String: Entry?] = try? await client.batch(page) else { return nil }
            channels += page.compactMap { entries[$0] ?? nil }
        }
        return channels
    }
}
