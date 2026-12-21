import CryptoKit
import Foundation

public struct SemanticVersion: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^v", with: "", options: .regularExpression)
        let parts = cleaned.split(separator: ".").prefix(3)
        guard parts.count >= 2,
              let maj = Int(parts[0]),
              let min = Int(parts[1]) else {
            return nil
        }
        let pat = parts.count >= 3 ? (Int(parts[2].prefix(while: \.isNumber)) ?? 0) : 0
        self.init(major: maj, minor: min, patch: pat)
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    public var description: String { "\(major).\(minor).\(patch)" }
}

public struct AvailableRelease: Equatable, Sendable {
    public let version: SemanticVersion
    public let tagName: String
    public let htmlURL: URL
    public let dmgURL: URL?
    public let dmgFileName: String?
    public let checksumsURL: URL?
    public let releaseNotes: String

    public init(
        version: SemanticVersion,
        tagName: String,
        htmlURL: URL,
        dmgURL: URL?,
        dmgFileName: String?,
        checksumsURL: URL?,
        releaseNotes: String
    ) {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.dmgURL = dmgURL
        self.dmgFileName = dmgFileName
        self.checksumsURL = checksumsURL
        self.releaseNotes = releaseNotes
    }
}

public enum UpdateCheckError: Error, Equatable, Sendable {
    case networkFailure(String)
    case invalidResponse
    case checksumMismatch(expected: String, actual: String)
    case checksumMissing
}

/// Pure-Swift GitHub Releases update checker with mandatory SHA-256 verification.
public final class GitHubReleaseUpdateChecker: @unchecked Sendable {
    public static let shared = GitHubReleaseUpdateChecker()
    public static let autoCheckKey = "io.github.niko0xdev.freejump.updates.auto-check"
    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/niko0xdev/freejump/releases/latest")!

    private let session: URLSession
    private let currentVersionProvider: @Sendable () -> String

    public init(
        session: URLSession = .shared,
        currentVersionProvider: @escaping @Sendable () -> String = { "0.7.13" }
    ) {
        self.session = session
        self.currentVersionProvider = currentVersionProvider
    }

    public static func currentArchSuffix() -> String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    public func checkForUpdate(arch: String = GitHubReleaseUpdateChecker.currentArchSuffix()) async -> Result<AvailableRelease?, UpdateCheckError> {
        var req = URLRequest(url: Self.latestReleaseAPI)
        req.setValue("FreeJump/\(currentVersionProvider())", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 8.0

        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let tag = obj["tag_name"] as? String,
                  let remoteVersion = SemanticVersion(tag),
                  let htmlStr = obj["html_url"] as? String,
                  let htmlURL = URL(string: htmlStr) else {
                return .failure(.invalidResponse)
            }
            guard let localVersion = SemanticVersion(currentVersionProvider()), remoteVersion > localVersion else {
                return .success(nil)
            }
            let assets = (obj["assets"] as? [[String: Any]]) ?? []
            var dmgURL: URL?
            var dmgName: String?
            var sumsURL: URL?
            for asset in assets {
                guard let name = asset["name"] as? String,
                      let dl = asset["browser_download_url"] as? String,
                      let url = URL(string: dl) else { continue }
                if name.hasSuffix("-\(arch).dmg") {
                    dmgURL = url
                    dmgName = name
                } else if name == "SHA256SUMS.txt" {
                    sumsURL = url
                }
            }
            let release = AvailableRelease(
                version: remoteVersion,
                tagName: tag,
                htmlURL: htmlURL,
                dmgURL: dmgURL,
                dmgFileName: dmgName,
                checksumsURL: sumsURL,
                releaseNotes: (obj["body"] as? String) ?? ""
            )
            return .success(release)
        } catch {
            return .failure(.networkFailure(error.localizedDescription))
        }
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func parseChecksum(forFileName fileName: String, fromSumsText sumsText: String) -> String? {
        for line in sumsText.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2 else { continue }
            let hash = String(parts[0]).lowercased()
            let name = String(parts.last!).replacingOccurrences(of: "*", with: "")
            if name == fileName && hash.count == 64 {
                return hash
            }
        }
        return nil
    }

    public static func verifyDownloadedDMG(data: Data, fileName: String, sumsText: String) -> Result<String, UpdateCheckError> {
        guard let expected = parseChecksum(forFileName: fileName, fromSumsText: sumsText) else {
            return .failure(.checksumMissing)
        }
        let actual = sha256Hex(of: data)
        guard actual == expected else {
            return .failure(.checksumMismatch(expected: expected, actual: actual))
        }
        return .success(actual)
    }
}
