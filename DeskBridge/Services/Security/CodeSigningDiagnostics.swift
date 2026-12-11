import AppKit
import Foundation
import Security

struct CodeSigningStatus: Equatable, Sendable {
    let isAdHocSigned: Bool
    let signingAuthority: String?
    let cdHashShort: String?
    let designatedRequirement: String?

    var preservesPermissionsAcrossUpdates: Bool {
        guard !isAdHocSigned else { return false }
        if let designatedRequirement,
           designatedRequirement.localizedCaseInsensitiveContains("cdhash") {
            return false
        }
        return true
    }

    var summaryText: String {
        if isAdHocSigned {
            return "临时签名（Ad-hoc）"
        }
        if let signingAuthority, !signingAuthority.isEmpty {
            return "证书签名（\(signingAuthority)）"
        }
        return "证书签名"
    }
}

enum CodeSigningDiagnostics {
    private static let conflictingScrollBundles: [(bundleID: String, displayName: String)] = [
        ("com.caldis.Mos", "Mos"),
        ("com.lujjjh.LinearMouse", "LinearMouse"),
        ("com.linearmouse.LinearMouse", "LinearMouse"),
        ("com.naotaka.BetterMouse", "BetterMouse"),
        ("com.nuebling.mac-mouse-fix", "Mac Mouse Fix")
    ]

    /// 通过官方 `Security.framework` 只读检测当前进程的代码签名状态（绝不绕过 TCC）。
    static func inspectCurrentProcess() -> CodeSigningStatus {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let secCode = code else {
            return CodeSigningStatus(isAdHocSigned: true, signingAuthority: nil, cdHashShort: nil, designatedRequirement: nil)
        }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(secCode, SecCSFlags(), &staticCode) == errSecSuccess, let sCode = staticCode else {
            return CodeSigningStatus(isAdHocSigned: true, signingAuthority: nil, cdHashShort: nil, designatedRequirement: nil)
        }

        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(
            sCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoCF
        )
        guard status == errSecSuccess, let info = infoCF as? [String: Any] else {
            return CodeSigningStatus(isAdHocSigned: true, signingAuthority: nil, cdHashShort: nil, designatedRequirement: nil)
        }

        let flags = (info[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        let adHocBit: UInt32 = 0x0002
        let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate]
        let isAdHoc = (flags & adHocBit) != 0 || (certs?.isEmpty ?? true)

        var authority: String?
        if let firstCert = certs?.first {
            var summaryCF: CFString?
            if let summary = SecCertificateCopySubjectSummary(firstCert) {
                summaryCF = summary
            }
            authority = summaryCF as String?
        }

        var cdHashShort: String?
        if let uniqueData = info[kSecCodeInfoUnique as String] as? Data, !uniqueData.isEmpty {
            cdHashShort = uniqueData.prefix(6).map { String(format: "%02x", $0) }.joined()
        }

        var designatedRequirement: String?
        var req: SecRequirement?
        if SecCodeCopyDesignatedRequirement(sCode, SecCSFlags(), &req) == errSecSuccess, let req {
            var reqCF: CFString?
            if SecRequirementCopyString(req, SecCSFlags(), &reqCF) == errSecSuccess {
                designatedRequirement = reqCF as String?
            }
        }

        return CodeSigningStatus(
            isAdHocSigned: isAdHoc,
            signingAuthority: authority,
            cdHashShort: cdHashShort,
            designatedRequirement: designatedRequirement
        )
    }

    static func detectConflictingScrollApps() -> [String] {
        var found: [String] = []
        var seen = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            guard let bid = app.bundleIdentifier else { continue }
            if let matched = conflictingScrollBundles.first(where: { $0.bundleID.caseInsensitiveCompare(bid) == .orderedSame }) {
                if seen.insert(matched.displayName).inserted {
                    found.append(matched.displayName)
                }
            }
        }
        return found
    }
}
