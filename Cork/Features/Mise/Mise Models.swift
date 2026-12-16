//
//  Mise Models.swift
//  Cork
//
//  Decodes the JSON that `mise ls --json` and `mise outdated --json` print.
//

import Foundation

/// Where a tool request came from, e.g. `~/.config/mise/config.toml`
struct MiseSource: Decodable, Hashable, Sendable
{
    let type: String
    let path: String
}

/// One entry of `mise ls --json`
struct MiseInstalledVersion: Decodable, Hashable, Sendable, Identifiable
{
    let version: String
    let requestedVersion: String?
    let installPath: String
    let source: MiseSource?
    let installed: Bool
    let active: Bool
    let symlinkedTo: String?

    var id: String
    {
        return "\(version)|\(installPath)"
    }

    enum CodingKeys: String, CodingKey
    {
        case version
        case requestedVersion = "requested_version"
        case installPath = "install_path"
        case source
        case installed
        case active
        case symlinkedTo = "symlinked_to"
    }

    init(from decoder: any Decoder) throws
    {
        let container: KeyedDecodingContainer<CodingKeys> = try decoder.container(keyedBy: CodingKeys.self)

        self.version = try container.decode(String.self, forKey: .version)
        self.requestedVersion = try container.decodeIfPresent(String.self, forKey: .requestedVersion)
        self.installPath = try container.decodeIfPresent(String.self, forKey: .installPath) ?? ""
        self.source = try container.decodeIfPresent(MiseSource.self, forKey: .source)
        self.installed = try container.decodeIfPresent(Bool.self, forKey: .installed) ?? true
        self.active = try container.decodeIfPresent(Bool.self, forKey: .active) ?? false
        self.symlinkedTo = try container.decodeIfPresent(String.self, forKey: .symlinkedTo)
    }
}

/// One entry of `mise outdated --json`
struct MiseOutdatedInfo: Decodable, Hashable, Sendable
{
    let name: String
    let requested: String?
    let current: String?
    /// The new request `mise upgrade --bump` would write, when the newest release is outside the configured range
    let bump: String?
    let latest: String
    let source: MiseSource?
    let releaseURL: String?

    enum CodingKeys: String, CodingKey
    {
        case name
        case requested
        case current
        case bump
        case latest
        case source
        case releaseURL = "release_url"
    }
}

struct MiseTool: Identifiable, Hashable, Sendable
{
    /// Full mise name, e.g. `node` or `npm:@anthropic-ai/claude-code`
    let name: String
    let versions: [MiseInstalledVersion]
    /// Newest release inside the configured range (`mise outdated`)
    let rangeUpdate: MiseOutdatedInfo?
    /// Newest release overall (`mise outdated --bump`)
    let bumpUpdate: MiseOutdatedInfo?

    var id: String
    {
        return name
    }

    /// `npm:@anthropic-ai/claude-code` -> `npm`; core tools have no backend prefix
    var backend: String?
    {
        guard let separatorIndex = name.firstIndex(of: ":") else { return nil }
        return String(name[..<separatorIndex])
    }

    var displayName: String
    {
        guard let separatorIndex = name.firstIndex(of: ":") else { return name }
        return String(name[name.index(after: separatorIndex)...])
    }

    var activeVersions: [MiseInstalledVersion]
    {
        return versions.filter(\.active)
    }

    /// Config file that sets this tool's version, if any
    var configSource: MiseSource?
    {
        return activeVersions.first?.source ?? rangeUpdate?.source ?? versions.compactMap(\.source).first
    }

    var isActive: Bool
    {
        return !activeVersions.isEmpty
    }

    func isInstalled(_ version: String) -> Bool
    {
        return versions.contains { $0.installed && $0.version == version }
    }

    /// A newer release that still has to be downloaded, inside the configured range
    var hasUpdateWithinRange: Bool
    {
        guard let rangeUpdate else { return false }
        return rangeUpdate.current != rangeUpdate.latest && !isInstalled(rangeUpdate.latest)
    }

    /// A newer release that still has to be downloaded, outside the configured range
    var hasUpdateOutsideRange: Bool
    {
        guard let bumpUpdate, bumpUpdate.bump != nil else { return false }
        return bumpUpdate.latest != bumpUpdate.current
            && bumpUpdate.latest != rangeUpdate?.latest
            && !isInstalled(bumpUpdate.latest)
    }

    /// The newest release is already downloaded but another version is in use.
    /// Not an update — just offer to switch to it.
    var installedNewerVersion: MiseInstalledVersion?
    {
        let candidates: [String] = [rangeUpdate?.latest, bumpUpdate?.latest].compactMap { $0 }

        return candidates
            .lazy
            .compactMap { latest in self.versions.first { $0.installed && !$0.active && $0.version == latest } }
            .first
    }

    var hasAnyUpdate: Bool
    {
        return hasUpdateWithinRange || hasUpdateOutsideRange
    }

    var iconName: String
    {
        switch backend
        {
        case "npm": return "shippingbox"
        case "cargo": return "gearshape.2"
        case "pipx", "uv": return "terminal"
        case "go": return "chevron.left.forwardslash.chevron.right"
        case "github", "ubi", "aqua", "http": return "arrow.down.circle"
        default: return "hammer"
        }
    }
}

extension String
{
    static let miseWindowID: String = "mise"
    static let npmWindowID: String = "npm"
}

enum MiseScope
{
    case mise, npm

    init(toolName: String)
    {
        self = toolName.hasPrefix("npm:") ? .npm : .mise
    }
}

struct MiseRegistryEntry: Decodable, Identifiable
{
    let short: String
    let backends: [String]
    let aliases: [String]?
    let description: String?

    var id: String { short }
    var displayName: String { String(short.trimmingPrefix("npm:")) }

    static func npmPackage(_ input: String) -> Self?
    {
        let name: String = String(input.trimmingCharacters(in: .whitespacesAndNewlines).trimmingPrefix("npm:"))
        guard name.utf8.count <= 214,
              name.wholeMatch(of: /(?:@[a-zA-Z0-9~-][a-zA-Z0-9_.~-]*\/)?[a-zA-Z0-9~][a-zA-Z0-9_.~-]*/) != nil
        else { return nil }
        return Self(short: "npm:\(name)", backends: ["npm:\(name)"], aliases: nil, description: nil)
    }

    static func available(in scope: MiseScope, registry: [Self], tools: [MiseTool]) -> [Self]
    {
        var seen: Set<String> = Set(tools.map(\.name))
        if scope == .npm
        {
            return registry.flatMap(\.backends).filter { $0.hasPrefix("npm:") && seen.insert($0).inserted }
                .compactMap(MiseRegistryEntry.npmPackage)
                .sorted { $0.short.localizedStandardCompare($1.short) == .orderedAscending }
        }
        return registry.filter { entry in
            !seen.contains(entry.short) && !(entry.aliases ?? []).contains(where: seen.contains)
        }
    }

    func matches(_ query: String) -> Bool
    {
        query.isEmpty || short.localizedCaseInsensitiveContains(query)
            || aliases?.contains { $0.localizedCaseInsensitiveContains(query) } == true
            || backends.contains { $0.localizedCaseInsensitiveContains(query) }
            || description?.localizedCaseInsensitiveContains(query) == true
    }
}
