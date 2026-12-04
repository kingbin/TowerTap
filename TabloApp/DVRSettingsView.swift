import SwiftUI
#if os(tvOS)
import CoreImage.CIFilterBuiltins
#endif

struct DVRSettingsView: View {
    @Binding var address: String
    @State private var draft = ""
    @State private var checking = false
    @State private var matches: [DVRDiscovery.Match] = []
    @State private var message: String?

    @State private var details = DVRSettingsDetails()
    @State private var edits: DVRSettingsDetails.Preferences?
    @State private var editingHost: String?
    @State private var saving = false
    @State private var confirmAutoDelete = false
    @State private var saveMessage: String?

    private var changes: [String: DVRSettingsDetails.SettingValue] {
        guard editingHost == host, let edits, let baseline = details.preferences else { return [:] }
        return edits.values.filter { baseline.values[$0.key] != $0.value }
    }

    private var host: String? {
        TabloClient.isPrivateIPv4(address) ? address : TabloClient.buildHost
    }

    var body: some View {
        NavigationStack {
            #if os(tvOS)
            VStack(alignment: .leading, spacing: 16) {
                Text("Settings")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 48)
                if host != nil {
                    Button {
                        guard !loadingDetails else { return }
                        Task { await refreshDetails() }
                    } label: {
                        Text(loadingDetails ? "Refreshing DVR Information…" : "Refresh DVR Information")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, 48)
                    .focusSection()
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        settingsSections
                    }
                    .padding(.horizontal, 48)
                    .padding(.vertical, 12)
                }
                .focusSection()
            }
            .padding(.top, 16)
            .background(TabloStyle.background.ignoresSafeArea())
            #else
            List {
                settingsSections
            }
            .navigationTitle("Settings")
            .tabloList()
            #endif
        }
        .task(id: host) { await refreshDetails() }
        .alert("Enable Auto-Delete Recordings?", isPresented: $confirmAutoDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Enable and Save", role: .destructive) { Task { await save() } }
        } message: {
            Text("The DVR can delete recordings when it needs space.")
        }
        .onAppear { draft = host ?? "" }
    }

    @ViewBuilder
    private var settingsSections: some View {
        if host != nil {
            #if os(tvOS)
            TVTabloWebSettings()
            #endif
            storageSection
            generalSection
            schedulingSection
            #if os(iOS)
            if !changes.isEmpty || saveMessage != nil { saveSection }
            #endif
            guideSection
            aboutSection
        }
        connectionSection
    }

    private var connectionSection: some View {
        Section("DVR Connection") {
            Button("Find a Tablo") { Task { await discover() } }
                .disabled(checking || saving)

            ForEach(matches) { match in
                Button("\(match.name) · \(match.host)") {
                    use(host: match.host, name: match.name)
                }
                .disabled(checking || saving)
            }

            TextField("DVR address", text: $draft)
                #if os(iOS)
                .keyboardType(.decimalPad)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .disabled(checking || saving)
            Button("Connect") { Task { await connect() } }
                .disabled(checking || saving || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
            toggle("Auto-Delete Recordings", \.autoDeleteRecordings)
        }
    }

    private var generalSection: some View {
        Section("General") {
            switchSetting("LED", \.led, enabled: "on", disabled: "off")
            qualityPicker("Recording Quality", \.recordingQuality, options: details.recordingQualities)
            qualityPicker("Live TV Quality", \.livetvQuality, options: details.liveQualities)
            switchSetting("Surround Sound", \.audio, enabled: "ac3", disabled: "aac")
            toggle("Fast Live TV Startup", \.fastLiveStartup)
            LabeledContent("Commercial Skip Detection", value: details.preferences?.commercialSkip?.capitalized ?? "Unavailable")
        }
    }

    private var schedulingSection: some View {
        Section("Scheduling") {
            toggle("Don’t Record Duplicates", \.excludeDuplicates)
            toggle("Extend Live Recordings", \.extendLiveRecordings)
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<DVRSettingsDetails.Preferences, Value?>,
                                fallback: Value) -> Binding<Value> {
        Binding {
            edits?[keyPath: key] ?? fallback
        } set: { value in
            edits?[keyPath: key] = value
            saveMessage = nil
        }
    }

    @ViewBuilder
    private func toggle(_ title: String, _ key: WritableKeyPath<DVRSettingsDetails.Preferences, Bool?>) -> some View {
        #if os(tvOS)
        let value = details.preferences?[keyPath: key]
        TVReadOnlySetting(title: title, value: value.map { $0 ? "On" : "Off" } ?? "Unavailable")
        #else
        if let value = edits?[keyPath: key] {
            Toggle(title, isOn: binding(key, fallback: value))
                .disabled(saving || loadingDetails)
        } else {
            LabeledContent(title, value: "Unavailable")
        }
        #endif
    }

    @ViewBuilder
    private func switchSetting(_ title: String, _ key: WritableKeyPath<DVRSettingsDetails.Preferences, String?>,
                               enabled: String, disabled: String) -> some View {
        #if os(tvOS)
        let value = details.preferences?[keyPath: key]
        TVReadOnlySetting(title: title, value: value == enabled ? "On" : value == disabled ? "Off" : "Unavailable")
        #else
        if let value = edits?[keyPath: key], value == enabled || value == disabled {
            let setting = binding(key, fallback: value)
            Toggle(title, isOn: Binding(get: { setting.wrappedValue == enabled },
                                        set: { setting.wrappedValue = $0 ? enabled : disabled }))
                .disabled(saving || loadingDetails)
        } else {
            LabeledContent(title, value: "Unavailable")
        }
        #endif
    }

    @ViewBuilder
    private func qualityPicker(_ title: String, _ key: WritableKeyPath<DVRSettingsDetails.Preferences, String?>,
                               options: [DVRSettingsDetails.Quality]) -> some View {
        #if os(tvOS)
        let value = details.preferences?[keyPath: key]
        TVReadOnlySetting(title: title, value: options.first { $0.path == value }?.name ?? "Unavailable")
        #else
        if let value = edits?[keyPath: key], let current = options.first(where: { $0.path == value }) {
            if options.count > 1 {
                Picker(title, selection: binding(key, fallback: value)) {
                    ForEach(options, id: \.path) { option in Text(option.name).tag(option.path) }
                }
                .disabled(saving || loadingDetails)
            } else {
                LabeledContent(title, value: current.name)
            }
        } else {
            LabeledContent(title, value: "Unavailable")
        }
        #endif
    }

    private var saveSection: some View {
        Section {
            if !changes.isEmpty {
                Button("Save Changes") {
                    if changes["auto_delete_recordings"] == .flag(true) {
                        confirmAutoDelete = true
                    } else {
                        Task { await save() }
                    }
                }
                .disabled(saving || loadingDetails || checking)
                Button("Discard Changes") {
                    edits = details.preferences
                    saveMessage = nil
                }
                .disabled(saving)
            }
            if saving { ProgressView("Saving to Tablo…") }
            if let saveMessage { Text(saveMessage).foregroundStyle(.secondary) }
        }
    }

    private func save() async {
        guard let host, !saving, !loadingDetails, !checking, !changes.isEmpty else { return }
        let patch = changes
        saving = true
        defer { saving = false }
        let client = TabloClient(host: host)
        do {
            _ = try await client.requestData("/settings/info", method: "PATCH",
                                             body: JSONEncoder().encode(patch))
            let saved: DVRSettingsDetails.Preferences = try await client.fetch("/settings/info")
            guard self.host == host else { return }
            details.preferences = saved
            guard patch.allSatisfy({ saved.values[$0.key] == $0.value }) else {
                saveMessage = "The DVR didn’t confirm every change. Review the remaining edits before retrying."
                return
            }
            edits = saved
            saveMessage = "Changes saved to Tablo."
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            saveMessage = "Your Tablo requires authorization to save settings. Your edits are still here."
        } catch {
            saveMessage = "Couldn’t confirm the save. Your edits are still here."
        }
    }

    private var guideSection: some View {
        Section("Guide") {
            LabeledContent("Last Updated", value: details.guide?.updated?.formatted(date: .abbreviated, time: .shortened) ?? "Unavailable")
            if let limit = details.guide?.availableThrough {
                LabeledContent("Listings Through", value: limit.formatted(date: .abbreviated, time: .shortened))
            }
            LabeledContent("Location", value: details.location?.location?.name ?? "Unavailable")
            if let channels = details.channels, !channels.isEmpty {
                NavigationLink {
                    DVRChannelLineup(channels: channels)
                } label: {
                    LabeledContent("Channel Lineup", value: "\(channels.count) Channels")
                }
            } else {
                LabeledContent("Channel Lineup", value: details.channels == nil ? "Unavailable" : "0 Channels")
            }
            #if os(iOS)
            Button("Refresh DVR Information") { Task { await refreshDetails() } }
                .disabled(loadingDetails || saving || !changes.isEmpty)
            if loadingDetails { ProgressView("Reading DVR…") }
            #endif
        }
    }

    private var aboutSection: some View {
        Section("About") {
            if let identity = details.identity {
                LabeledContent("Name", value: identity.name)
                if let model = identity.model?.name { LabeledContent("Model", value: model) }
                if let tuners = identity.model?.tuners { LabeledContent("Tuners", value: tuners.formatted()) }
                if let firmware = identity.version { LabeledContent("Tablo Firmware", value: firmware) }
                if let serial = identity.serialNumber {
                    LabeledContent("Tablo Serial Number", value: serial)
                }
            }
            LabeledContent("App", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unavailable")
            LabeledContent("Tablo IP Address", value: host ?? "Unavailable")
            if details.preferences?.dataCollection != nil {
                toggle("Viewing Data", \.dataCollection)
            }
        }
    }

    @State private var loadingDetails = false

    private func refreshDetails() async {
        guard let host, !saving else { return }
        if editingHost != host {
            editingHost = host
            details = DVRSettingsDetails()
            edits = nil
            saveMessage = nil
        }
        loadingDetails = true
        let snapshot = await DVRSettingsDetails.load(host: host)
        guard !Task.isCancelled, self.host == host else { return }
        let hasEdits = !changes.isEmpty
        details = snapshot
        if !hasEdits { edits = snapshot.preferences }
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

#if os(tvOS)
private struct TVReadOnlySetting: View {
    let title: String
    let value: String
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent(title, value: value)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(focused ? Color.white.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
    }
}

private struct TVTabloWebSettings: View {
    private static let address = "http://my.tablotv.com/"
    private static let code: CGImage? = {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(address.utf8)
        guard let output = filter.outputImage else { return nil }
        let image = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        return CIContext().createCGImage(image, from: image.extent)
    }()

    var body: some View {
        HStack(spacing: 32) {
            if let code = Self.code {
                Image(decorative: code, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 210, height: 210)
                    .padding(40)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
            }
            VStack(alignment: .leading, spacing: 16) {
                Text("Manage DVR Settings")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Scan to open the Tablo web app, or visit \(Self.address) in Safari on a Mac on the same network. Select Settings in the web app to make changes.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.bottom, 16)
    }
}
#endif

private struct DVRChannelLineup: View {
    let channels: [Entry]
    @State private var search = ""

    private var visibleChannels: [Entry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return channels }
        return channels.filter { entry in
            [entry.title, entry.channel?.network, entry.channel?.callSign,
             entry.channelNumber?.replacingOccurrences(of: ".", with: "-")]
                .compactMap { $0 }
                .contains { $0.localizedStandardContains(query) }
        }
    }

    var body: some View {
        List(visibleChannels) { entry in
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.headline)
                    if let network = entry.channel?.network, !network.isEmpty,
                       network != entry.channelName {
                        Text(network).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if entry.channel?.favourite == true {
                    Image(systemName: "star.fill")
                        .foregroundStyle(TabloStyle.accent)
                        .accessibilityLabel("Favorite")
                }
                if let resolution = entry.channel?.resolution, !resolution.isEmpty {
                    Text(resolution.replacingOccurrences(of: "_", with: " ").uppercased())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .overlay {
            if visibleChannels.isEmpty { ContentUnavailableView.search(text: search) }
        }
        .searchable(text: $search, prompt: "Channel number, station, or network")
        .navigationTitle("Channel Lineup")
        #if os(iOS)
        .tabloList()
        #endif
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
        let limit: String?

        var updated: Date? { lastUpdate.flatMap { ISO8601DateFormatter().date(from: $0) } }
        var availableThrough: Date? {
            guard let limit else { return nil }
            if let date = ISO8601DateFormatter().date(from: limit) { return date }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd'T'HH:mmXXXXX"
            return formatter.date(from: limit)
        }
    }

    struct Location: Decodable {
        struct Place: Decodable { let name: String? }
        let location: Place?
    }

    enum SettingValue: Encodable, Equatable {
        case text(String)
        case flag(Bool)

        func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case let .text(text): try value.encode(text)
            case let .flag(flag): try value.encode(flag)
            }
        }
    }

    struct Preferences: Decodable {
        var led: String?
        var recordingQuality: String?
        var livetvQuality: String?
        var audio: String?
        var fastLiveStartup: Bool?
        let commercialSkip: String?
        var autoDeleteRecordings: Bool?
        var excludeDuplicates: Bool?
        var extendLiveRecordings: Bool?
        var dataCollection: Bool?

        var values: [String: SettingValue] {
            [
                "led": led.map(SettingValue.text),
                "recording_quality": recordingQuality.map(SettingValue.text),
                "livetv_quality": livetvQuality.map(SettingValue.text),
                "audio": audio.map(SettingValue.text),
                "fast_live_startup": fastLiveStartup.map(SettingValue.flag),
                "auto_delete_recordings": autoDeleteRecordings.map(SettingValue.flag),
                "exclude_duplicates": excludeDuplicates.map(SettingValue.flag),
                "extend_live_recordings": extendLiveRecordings.map(SettingValue.flag),
                "data_collection": dataCollection.map(SettingValue.flag)
            ].compactMapValues { $0 }
        }
    }

    struct Quality: Decodable {
        let name: String
        let path: String
        let available: Bool?
    }

    var identity: DVRIdentity?
    var drives: [Drive]?
    var guide: Guide?
    var location: Location?
    var channels: [Entry]?
    var preferences: Preferences?
    var recordingQualities: [Quality] = []
    var liveQualities: [Quality] = []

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
        async let recordingQualities = qualities("/settings/recording_qualities", current: preferences?.recordingQuality, client: client)
        async let liveQualities = qualities("/settings/recording_qualities/live", current: preferences?.livetvQuality, client: client)
        return await Self(identity: identity, drives: drives?.filter(\.connected),
                          guide: guide, location: location, channels: channels,
                          preferences: preferences, recordingQualities: recordingQualities, liveQualities: liveQualities)
    }

    private static func qualities(_ endpoint: String, current: String?, client: TabloClient) async -> [Quality] {
        guard let current else { return [] }
        var paths: [String] = (try? await client.fetch(endpoint, timeout: 7)) ?? []
        if !paths.contains(current) { paths.append(current) }
        paths = paths.filter { $0.wholeMatch(of: /\/settings\/recording_qualities\/[0-9]+/) != nil }
        guard let items: [String: Quality?] = try? await client.batch(paths) else { return [] }
        return paths.compactMap { path in
            guard let item = items[path] ?? nil, item.path == path,
                  item.available == true || path == current else { return nil }
            return item
        }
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
