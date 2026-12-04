import Foundation

struct DVRIdentity: Decodable {
    let product: String
    let name: String
    let serverId: String?
    let version: String?
    let serialNumber: String?
    let model: Model?

    struct Model: Decodable {
        let name: String?
        let tuners: Int?
    }

    static func check(_ host: String, timeout: TimeInterval = 7) async throws -> Self {
        guard TabloClient.isPrivateIPv4(host) else { throw URLError(.badURL) }
        let device: Self = try await TabloClient(host: host).fetch("/server/info", timeout: timeout)
        guard device.product == "tablo" else { throw URLError(.cannotParseResponse) }
        return device
    }
}

enum DVRDiscovery {
    struct Match: Identifiable {
        let host: String
        let name: String

        var id: String { host }
    }

    private struct DirectoryResponse: Decodable {
        struct Candidate: Decodable {
            let privateIP: String?
            let serverID: String?

            enum CodingKeys: String, CodingKey {
                case privateIP = "private_ip"
                case serverID = "serverid"
            }
        }

        let success: Bool
        let cpes: [Candidate]?
    }

    static func find() async throws -> [Match] {
        let url = URL(string: "https://api.tablotv.com/assocserver/getipinfo/")!
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { throw URLError(.badServerResponse) }
        let directory = try JSONDecoder().decode(DirectoryResponse.self, from: data)
        guard directory.success else { throw URLError(.badServerResponse) }

        var matches: [Match] = []
        for candidate in (directory.cpes ?? []).prefix(8) {
            try Task.checkCancellation()
            guard let host = candidate.privateIP, TabloClient.isPrivateIPv4(host),
                  let id = candidate.serverID, !id.isEmpty,
                  !matches.contains(where: { $0.host == host }),
                  let device = try? await DVRIdentity.check(host, timeout: 3.5),
                  device.serverId == id else { continue }
            matches.append(Match(host: host, name: device.name))
        }
        try Task.checkCancellation()
        return matches
    }
}
