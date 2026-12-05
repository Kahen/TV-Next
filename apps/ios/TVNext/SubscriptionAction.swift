import CoreGraphics
import CoreImage
import Foundation

/// Bounded, user-initiated subset of FongMi type-4 action JSON.
/// `web` is never automatically opened. Cookie polling and embedded WebViews
/// are deliberately unsupported: no browser credentials are read or forwarded.
struct NativeSubscriptionAction: Decodable {
    struct Web: Decodable {
        struct Cookie: Decodable {
            let url: String?
            let keys: [String]?
        }
        let url: String
        let mode: String?
        let cookie: [Cookie]?

        /// FongMi providers may return either {"web":"https://..."} or
        /// {"web":{"url":"https://...","mode":"browser"}}.
        /// Both forms remain explicit user-initiated external navigation.
        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if let address = try? single.decode(String.self) {
                url = address
                mode = nil
                cookie = nil
                return
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            url = try fields.decode(String.self, forKey: .url)
            mode = try fields.decodeIfPresent(String.self, forKey: .mode)
            cookie = try fields.decodeIfPresent([Cookie].self, forKey: .cookie)
        }

        private enum CodingKeys: String, CodingKey { case url, mode, cookie }

        var externalURL: URL? {
            guard url.utf8.count <= 4096, !url.isEmpty else { return nil }
            let lower = url.lowercased()
            guard lower.hasPrefix("https://") || lower.hasPrefix("http://") else { return nil }
            guard !url.unicodeScalars.contains(where: { $0.value <= 32 || $0.value == 127 || $0.value == 92 }),
                  let parsed = URLComponents(string: url),
                  let scheme = parsed.scheme?.lowercased(),
                  scheme == "https" || scheme == "http",
                  let host = parsed.host, !host.isEmpty,
                  parsed.user == nil, parsed.password == nil,
                  mode == nil || mode == "browser" || mode == "view" else { return nil }
            return parsed.url
        }

        var limitedBrowserFeatures: Bool { mode == "view" || cookie != nil }
    }

    let msg: String?
    let web: Web?

    var message: String? {
        guard let trimmed = msg?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(512))
    }
    var link: URL? { web?.externalURL }
    var qrURL: URL? {
        guard let link, link.scheme?.lowercased() == "https",
              link.absoluteString.utf8.count <= 768,
              link.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return link
    }
    var unsupported: Bool { (web == nil && message == nil) || (web != nil && link == nil) }
    var limitedBrowserFeatures: Bool { link != nil && (web?.limitedBrowserFeatures ?? false) }
}


/// Renders the validated link locally without resolving or contacting the provider.
enum NativeSubscriptionActionQR {
    static func destination(for url: URL) -> String {
        let host = url.host ?? ""
        let formatted = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return url.port.map { "\(formatted):\($0)" } ?? formatted
    }

    static func image(for action: NativeSubscriptionAction) -> CGImage? {
        guard let url = action.qrURL,
              let generator = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        generator.setValue(Data(url.absoluteString.utf8), forKey: "inputMessage")
        generator.setValue("M", forKey: "inputCorrectionLevel")
        guard let matrix = generator.outputImage, !matrix.extent.isEmpty else { return nil }

        // Four light modules on every edge keep the code readable in dark mode.
        let border = matrix.extent.insetBy(dx: -4, dy: -4)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: border)
        let padded = matrix.composited(over: white)
            .transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        return CIContext().createCGImage(padded, from: padded.extent)
    }
}
