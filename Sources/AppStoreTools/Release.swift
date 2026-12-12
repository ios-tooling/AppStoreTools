import Foundation

public enum Platform: String, Codable, Sendable {
    case iOS = "IOS"
    case macOS = "MAC_OS"
    case tvOS = "TV_OS"
    case visionOS = "VISION_OS"
}

public struct App: Identifiable, Sendable, Equatable {
    public let id: String
    public let bundleID: String
    public let name: String
}

public struct Build: Identifiable, Sendable, Equatable {
    public let id: String
    public let number: String?
    public let processingState: String?
}

public struct Localization: Identifiable, Sendable, Equatable {
    public let id: String
    public let locale: String
    public let whatsNew: String?
}

public struct Release: Identifiable, Sendable, Equatable {
    public let id: String
    public let app: App
    public let platform: Platform
    public let version: String
    public let state: String?
    public let build: Build?
    public let localizations: [Localization]
}

private struct Resource<Attributes: Decodable>: Decodable {
    let id: String
    let attributes: Attributes
}
private struct AppAttributes: Decodable {
    let bundleId: String
    let name: String
}
private struct Notes: Decodable {
    let locale: String
    let whatsNew: String?
}
struct BuildResource: Decodable {
    struct Attributes: Decodable {
        let version: String?
        let processingState: String?
    }
    let id: String
    let attributes: Attributes
}
private struct Version: Decodable {
    struct Attributes: Decodable {
        let platform: String
        let versionString: String
        let appVersionState: String?
    }
    struct Relationships: Decodable {
        struct Link: Decodable {
            struct Identifier: Decodable { let id: String }
            let data: Identifier?
        }
        let build: Link
    }
    let id: String
    let attributes: Attributes
    let relationships: Relationships
}

private func validID(_ id: String) throws -> String {
    guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    else { throw AppStoreError.invalidResponse }
    return id
}

extension AppStoreClient {
    /// Returns all accessible apps, optionally limited to one bundle identifier.
    public func apps(bundleID: String? = nil) async throws -> [App] {
        var query = [URLQueryItem]()
        if let bundleID {
            guard !bundleID.isEmpty, !bundleID.contains(",") else { throw AppStoreError.invalidInput }
            query.append(.init(name: "filter[bundleId]", value: bundleID))
        }
        return try await pages(Resource<AppAttributes>.self, path: "/v1/apps", query: query)
            .flatMap(\.data)
            .filter { bundleID == nil || $0.attributes.bundleId == bundleID }
            .map { App(id: $0.id, bundleID: $0.attributes.bundleId, name: $0.attributes.name) }
    }

    /// Resolves exactly one app and version and reads its attached build and localized release notes.
    public func release(bundleID: String, platform: Platform, version: String) async throws -> Release {
        guard !version.isEmpty, !version.contains(",") else { throw AppStoreError.invalidInput }
        let matches = try await apps(bundleID: bundleID)
        guard let app = matches.first else { throw AppStoreError.appNotFound }
        guard matches.count == 1 else { throw AppStoreError.ambiguousApp }
        let versions = try await pages(Version.self, path: "/v1/apps/\(validID(app.id))/appStoreVersions", query: [
            .init(name: "filter[platform]", value: platform.rawValue),
            .init(name: "filter[versionString]", value: version),
            .init(name: "include", value: "build")
        ])
        let selected = versions.flatMap(\.data).filter {
            $0.attributes.platform == platform.rawValue && $0.attributes.versionString == version
        }
        guard let item = selected.first else { throw AppStoreError.versionNotFound }
        guard selected.count == 1 else { throw AppStoreError.ambiguousVersion }
        var build: Build?
        if let id = item.relationships.build.data?.id {
            guard let resource = versions.flatMap({ $0.included ?? [] }).first(where: { $0.id == id })
            else { throw AppStoreError.invalidResponse }
            build = Build(id: id, number: resource.attributes.version, processingState: resource.attributes.processingState)
        }
        let path = "/v1/appStoreVersions/\(try validID(item.id))/appStoreVersionLocalizations"
        let notes = try await pages(Resource<Notes>.self, path: path).flatMap(\.data).map {
            Localization(id: $0.id, locale: $0.attributes.locale, whatsNew: $0.attributes.whatsNew)
        }.sorted { $0.locale < $1.locale }
        return Release(id: item.id, app: app, platform: platform, version: version,
                       state: item.attributes.appVersionState, build: build, localizations: notes)
    }
}
