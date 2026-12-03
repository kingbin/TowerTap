import SwiftUI

struct DVRSettingsView: View {
    @Binding var address: String
    @State private var draft = ""
    @State private var checking = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("DVR Connection").font(.title2.bold())
            Text("Enter your legacy Tablo’s local IPv4 address.")
                .foregroundStyle(.secondary)
            TextField("DVR address", text: $draft)
                #if os(iOS)
                .keyboardType(.decimalPad)
                .textInputAutocapitalization(.never)
                .textFieldStyle(.roundedBorder)
                #endif
                .autocorrectionDisabled()
                .disabled(checking)
            Button("Connect") { Task { await connect() } }
                .disabled(checking || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if checking { ProgressView("Checking DVR…") }
            if let message { Text(message).foregroundStyle(.secondary) }
        }
        .padding()
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { draft = address.isEmpty ? TabloClient.buildHost ?? "" : address }
    }

    private func connect() async {
        struct Device: Decodable {
            let product: String
            let name: String
        }
        let host = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TabloClient.isPrivateIPv4(host) else {
            message = "Use a private IPv4 address such as 192.168.0.25."
            return
        }
        checking = true
        message = nil
        defer { checking = false }

        do {
            let device: Device = try await TabloClient(host: host).fetch("/server/info", timeout: 7)
            guard device.product == "tablo" else {
                message = "That address did not identify a legacy Tablo."
                return
            }
            address = host
            message = "Connected to \(device.name)."
        } catch {
            message = "Couldn’t reach a legacy Tablo at that address. Check the address and your local network."
        }
    }
}
