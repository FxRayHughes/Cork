//
//  Mise Download Routes.swift
//  Cork
//
//  Where mise downloads come from. Priority for every request:
//    1. a domestic mirror, when one exists for that kind of file (connected to directly)
//    2. otherwise the system proxy, when one is configured
//    3. otherwise a direct connection
//
//  Mirrors were checked from mainland China on 2026-12-12. Each one serves the same files and
//  checksums as upstream, so mise still verifies every download.
//

import CorkShared
import Defaults
import Foundation

extension Defaults.Keys
{
    static let miseUseMirrors: Key<Bool> = .init("miseUseMirrors", default: true)
    static let miseUseSystemProxy: Key<Bool> = .init("miseUseSystemProxy", default: true)
}

struct MiseMirror: Identifiable, Sendable
{
    let id: String
    /// Shown in the settings list
    let tool: String
    let mirrorBase: String
    /// Host the mirror lives on, so the proxy can be bypassed for it
    let host: String
    let environment: [String: String]
}

enum MiseDownloadRoutes
{
    static let mirrors: [MiseMirror] = [
        .init(
            id: "node",
            tool: "Node.js",
            mirrorBase: "https://npmmirror.com/mirrors/node/",
            host: "npmmirror.com",
            environment: ["MISE_NODE_MIRROR_URL": "https://npmmirror.com/mirrors/node/"]
        ),
        .init(
            id: "npm",
            tool: "npm:",
            mirrorBase: "https://registry.npmmirror.com",
            host: "registry.npmmirror.com",
            environment: ["npm_config_registry": "https://registry.npmmirror.com"]
        ),
        .init(
            id: "pypi",
            tool: "pipx: / pypi:",
            mirrorBase: "https://mirrors.ustc.edu.cn/pypi/simple",
            host: "mirrors.ustc.edu.cn",
            environment: [
                "PIP_INDEX_URL": "https://mirrors.ustc.edu.cn/pypi/simple",
                "UV_INDEX_URL": "https://mirrors.ustc.edu.cn/pypi/simple",
                "UV_DEFAULT_INDEX": "https://mirrors.ustc.edu.cn/pypi/simple"
            ]
        ),
        .init(
            id: "rust",
            tool: "Rust",
            mirrorBase: "https://mirrors.ustc.edu.cn/rust-static",
            host: "mirrors.ustc.edu.cn",
            environment: [
                "RUSTUP_DIST_SERVER": "https://mirrors.ustc.edu.cn/rust-static",
                "RUSTUP_UPDATE_ROOT": "https://mirrors.ustc.edu.cn/rust-static/rustup"
            ]
        ),
        /// The Go mirrors do not publish `.sha256` files, so only the archive is rewritten and
        /// the small checksum still comes from dl.google.com (through the proxy, if there is one)
        .init(
            id: "go",
            tool: "Go",
            mirrorBase: "https://mirrors.nju.edu.cn/golang",
            host: "mirrors.nju.edu.cn",
            environment: [
                "MISE_URL_REPLACEMENTS": #"{"regex:^https://dl\\.google\\.com/go/(go[0-9][^/]*\\.tar\\.gz)$":"https://mirrors.nju.edu.cn/golang/$1"}"#
            ]
        )
    ]

    struct Summary: Sendable
    {
        let mirrorsEnabled: Bool
        let proxyURL: String?
    }

    /// Apply the routing rules to an environment that mise will run with
    @MainActor
    static func apply(to environment: inout [String: String]) -> Summary
    {
        let useMirrors: Bool = Defaults[.miseUseMirrors]
        let useProxy: Bool = Defaults[.miseUseSystemProxy]

        /// Proxy variables Cork or the shell may already have set
        let proxyKeys: [String] = ["HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "all_proxy"]

        var proxyURL: String? = proxyKeys
            .compactMap { environment[$0] }
            .first { $0.contains("://") }

        if proxyURL == nil, let systemProxy = AppConstants.shared.proxySettings
        {
            proxyURL = "http://\(systemProxy.host):\(systemProxy.port)"
        }

        for key in proxyKeys
        {
            environment.removeValue(forKey: key)
        }

        if !useProxy
        {
            proxyURL = nil
        }

        if let proxyURL
        {
            for key in ["HTTPS_PROXY", "HTTP_PROXY", "https_proxy", "http_proxy"]
            {
                environment[key] = proxyURL
            }
        }

        if useMirrors
        {
            for mirror in mirrors
            {
                /// A value the user set in their own shell wins over Cork's default
                for (key, value) in mirror.environment where environment[key] == nil
                {
                    environment[key] = value
                }
            }

            /// Mirrors are reached directly, never through the proxy
            let mirrorHosts: Set<String> = Set(mirrors.map(\.host))
            let existingBypass: [String] = (environment["NO_PROXY"] ?? environment["no_proxy"] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

            let bypassList: String = (existingBypass + mirrorHosts.sorted().filter { !existingBypass.contains($0) })
                .joined(separator: ",")

            environment["NO_PROXY"] = bypassList
            environment["no_proxy"] = bypassList
        }

        return .init(mirrorsEnabled: useMirrors, proxyURL: proxyURL)
    }
}
