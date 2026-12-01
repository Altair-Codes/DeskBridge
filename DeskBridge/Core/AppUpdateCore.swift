import Foundation

public struct SemanticVersion: Comparable, Equatable, Hashable, Sendable {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let isPrerelease: Bool

    public init(major: Int, minor: Int, patch: Int, isPrerelease: Bool = false) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.isPrerelease = isPrerelease
    }

    public init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        guard !trimmed.isEmpty else { return nil }

        let partsByDash = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreString = String(partsByDash[0])
        let isPre = partsByDash.count > 1

        let segments = coreString.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(segments.count) else { return nil }
        var nums: [Int] = []
        for seg in segments {
            guard let n = Int(seg), n >= 0 else { return nil }
            nums.append(n)
        }
        major = nums[0]
        minor = nums.count > 1 ? nums[1] : 0
        patch = nums.count > 2 ? nums[2] : 0
        isPrerelease = isPre
    }

    public var displayString: String {
        "\(major).\(minor).\(patch)\(isPrerelease ? "-pre" : "")"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        return lhs.isPrerelease && !rhs.isPrerelease
    }
}

public struct GitHubReleaseAsset: Codable, Equatable, Sendable {
    public let name: String
    public let browserDownloadURL: URL
    public let size: Int

    public init(name: String, browserDownloadURL: URL, size: Int) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }
}

public struct GitHubReleasePayload: Codable, Equatable, Sendable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: URL
    public let publishedAt: String?
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [GitHubReleaseAsset]

    public init(
        tagName: String,
        name: String?,
        body: String?,
        htmlURL: URL,
        publishedAt: String?,
        draft: Bool,
        prerelease: Bool,
        assets: [GitHubReleaseAsset]
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.draft = draft
        self.prerelease = prerelease
        self.assets = assets
    }

    private enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case draft
        case prerelease
        case assets
    }
}

public struct ReleaseInfo: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let title: String
    public let releaseNotes: String
    public let htmlURL: URL
    public let zipAsset: GitHubReleaseAsset
    public let sha256Asset: GitHubReleaseAsset?

    public init(
        version: SemanticVersion,
        tagName: String,
        title: String,
        releaseNotes: String,
        htmlURL: URL,
        zipAsset: GitHubReleaseAsset,
        sha256Asset: GitHubReleaseAsset?
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.releaseNotes = releaseNotes
        self.htmlURL = htmlURL
        self.zipAsset = zipAsset
        self.sha256Asset = sha256Asset
    }
}

public enum ReleaseCheckResult: Equatable, Sendable {
    case upToDate(current: SemanticVersion, latest: SemanticVersion)
    case updateAvailable(ReleaseInfo)
    case noSuitableAsset(version: SemanticVersion)
    case invalidVersion
}

public enum AppUpdateCore {
    public static func evaluate(currentVersionString: String, release: GitHubReleasePayload) -> ReleaseCheckResult {
        guard let current = SemanticVersion(parsing: currentVersionString),
              let latest = SemanticVersion(parsing: release.tagName) else {
            return .invalidVersion
        }
        guard !release.draft else {
            return .upToDate(current: current, latest: current)
        }
        guard latest > current else {
            return .upToDate(current: current, latest: latest)
        }

        let zipAssets = release.assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        guard let chosenZip = zipAssets.first(where: { $0.name.localizedCaseInsensitiveContains("DeskBridge") }) ?? zipAssets.first else {
            return .noSuitableAsset(version: latest)
        }

        let expectedChecksumName = "\(chosenZip.name).sha256".lowercased()
        let checksumAsset = release.assets.first(where: { $0.name.lowercased() == expectedChecksumName })
            ?? release.assets.first(where: { $0.name.lowercased().hasSuffix(".sha256") })

        let title = (release.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? release.name!.trimmingCharacters(in: .whitespacesAndNewlines)
            : release.tagName
        let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return .updateAvailable(
            ReleaseInfo(
                version: latest,
                tagName: release.tagName,
                title: title,
                releaseNotes: notes,
                htmlURL: release.htmlURL,
                zipAsset: chosenZip,
                sha256Asset: checksumAsset
            )
        )
    }

    public static func parseSHA256Checksum(from text: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let token = rawLine.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
            let lowered = token.lowercased()
            if lowered.count == 64, lowered.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) {
                return lowered
            }
        }
        return nil
    }

    public static func parseTagName(fromReleaseURL url: URL) -> String? {
        let components = url.pathComponents
        guard let tagIndex = components.lastIndex(of: "tag"),
              tagIndex + 1 < components.count else {
            return nil
        }
        let rawTag = components[tagIndex + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawTag.isEmpty, SemanticVersion(parsing: rawTag) != nil else {
            return nil
        }
        return rawTag
    }

    public static func makeFallbackPayload(
        owner: String,
        repo: String,
        tagName: String,
        zipSize: Int = 0
    ) -> GitHubReleasePayload? {
        let trimmedTag = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SemanticVersion(parsing: trimmedTag) != nil,
              let htmlURL = URL(string: "https://github.com/\(owner)/\(repo)/releases/tag/\(trimmedTag)"),
              let zipURL = URL(string: "https://github.com/\(owner)/\(repo)/releases/download/\(trimmedTag)/DeskBridge-\(trimmedTag).zip"),
              let shaURL = URL(string: "https://github.com/\(owner)/\(repo)/releases/download/\(trimmedTag)/DeskBridge-\(trimmedTag).zip.sha256") else {
            return nil
        }
        let zipAsset = GitHubReleaseAsset(
            name: "DeskBridge-\(trimmedTag).zip",
            browserDownloadURL: zipURL,
            size: max(0, zipSize)
        )
        let shaAsset = GitHubReleaseAsset(
            name: "DeskBridge-\(trimmedTag).zip.sha256",
            browserDownloadURL: shaURL,
            size: 0
        )
        return GitHubReleasePayload(
            tagName: trimmedTag,
            name: "DeskBridge \(trimmedTag)",
            body: "已通过 GitHub Release 页面通道检测到新版本 \(trimmedTag)，点击下方按钮即可校验 SHA-256 并热更新。",
            htmlURL: htmlURL,
            publishedAt: nil,
            draft: false,
            prerelease: trimmedTag.contains("-"),
            assets: [zipAsset, shaAsset]
        )
    }
}
