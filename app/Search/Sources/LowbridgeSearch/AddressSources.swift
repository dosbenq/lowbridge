import Foundation

/// The address sources outside the search shards, for the licence screen (address-sources.json, the catalogue the files are built from).
public struct AddressSource: Decodable, Identifiable, Sendable {
    public var id: String, slug: String, name: String, state: String, credit: String, licence: String, link: String, notice: String
    var off: Bool?

    /// Every source in use, in the catalogue's order.
    public static let all: [AddressSource] = {
        struct Catalogue: Decodable { var sources: [AddressSource] }
        guard let u = Bundle.module.url(forResource: "address-sources", withExtension: "json"), let d = try? Data(contentsOf: u),
              let c = try? JSONDecoder().decode(Catalogue.self, from: d) else { return [] }
        return c.sources.filter { !($0.off ?? false) }
    }()
}
