import Accessibility
import Foundation

func fileLink(fromCustomContent data: Data) -> String? {
    guard let content = try? NSKeyedUnarchiver.unarchivedObject(
        ofClasses: [NSArray.self, AXCustomContent.self], from: data
    ) as? [AXCustomContent],
          content.count == 1, let path = content.first?.value,
          path.hasPrefix("/"), path.count > 1, !path.hasPrefix("//"),
          path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    return URL(fileURLWithPath: path, isDirectory: path.hasSuffix("/")).absoluteString
}

func standaloneLink(_ text: String) -> String? {
    let lowercaseText = text.lowercased()
    guard lowercaseText.hasPrefix("https://") || lowercaseText.hasPrefix("http://") else { return nil }
    guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
    let range = NSRange(location: 0, length: text.utf16.count)
    // shortcut: only whole HTTP(S) URL text elements, use text markers if editors combine URLs with prose.
    guard let match = detector.firstMatch(in: text, range: range), match.range == range,
          let url = match.url else { return nil }
    return url.absoluteString
}

struct TruncatedWebLink {
    private let prefix: String
    private let suffix: String

    init?(_ text: String) {
        guard text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let ellipsis = text.range(of: "…", options: [.anchored, .backwards])
                ?? text.range(of: "...", options: [.anchored, .backwards])
                ?? text.range(of: "…")
                ?? text.range(of: "...") else { return nil }
        let prefix = String(text[..<ellipsis.lowerBound])
        let suffix = String(text[ellipsis.upperBound...])
        let explicitAddress = webLinkAddress(prefix)
        let address = explicitAddress ?? prefix[...]
        // Keep literal dots inside complete links with an explicit scheme.
        guard (suffix.isEmpty || explicitAddress == nil),
              let host = URLComponents(string: "https://" + address)?.host, !host.isEmpty,
              explicitAddress != nil || host.contains(".") else { return nil }
        self.prefix = prefix
        self.suffix = suffix
    }

    func destination(from text: String) -> String? {
        let expectedAddress = webLinkAddress(prefix)
        let addressPrefix = expectedAddress ?? prefix[...]
        guard let address = webLinkAddress(text),
              text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let host = URLComponents(string: text)?.host, !host.isEmpty,
              address.hasPrefix(addressPrefix),
              address.dropFirst(addressPrefix.count).hasSuffix(suffix) else { return nil }
        if let expectedAddress,
           text[..<address.startIndex].lowercased() != prefix[..<expectedAddress.startIndex].lowercased() {
            return nil
        }
        return text
    }
}

private func webLinkAddress(_ text: String) -> Substring? {
    let lowercase = text.lowercased()
    if lowercase.hasPrefix("https://") { return text.dropFirst(8) }
    if lowercase.hasPrefix("http://") { return text.dropFirst(7) }
    return nil
}

func destinationLabel(_ value: String) -> String {
    guard let url = URLComponents(string: value) else { return "Link" }
    if url.scheme?.lowercased() == "file", url.host?.isEmpty != false, !url.path.isEmpty {
        return url.path
    }
    if let host = url.host, !host.isEmpty {
        let port = url.port.map { ":\($0)" } ?? ""
        let query = url.percentEncodedQuery.map { "?\($0)" } ?? ""
        let fragment = url.percentEncodedFragment.map { "#\($0)" } ?? ""
        return host + port + url.percentEncodedPath + query + fragment
    }
    if let scheme = url.scheme { return "\(scheme) link" }
    return "Link"
}
