import SwiftUI
import UniformTypeIdentifiers

final class ShareController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let fallback = items.compactMap { $0.attributedContentText?.string }.first ?? ""
        let providers = items.flatMap { $0.attachments ?? [] }
        for provider in providers {
            let types = provider.registeredTypeIdentifiers
            guard let type = types.first(where: { UTType($0)?.conforms(to: .plainText) == true })
                    ?? types.first(where: { UTType($0)?.conforms(to: .text) == true }) else { continue }
            provider.loadItem(forTypeIdentifier: type, options: nil) { [weak self] item, _ in
                let text = Self.string(item) ?? fallback
                Task { @MainActor [weak self] in self?.presentText(text) }
            }
            return
        }
        presentText(fallback)
    }

    // A host may vend an NSString, an attributed string, UTF-8 bytes or a
    // temporary file. Read the file while the provider callback owns it.
    nonisolated private static func string(_ item: NSSecureCoding?) -> String? {
        if let string = item as? String { return string }
        if let attributed = item as? NSAttributedString { return attributed.string }
        let data: Data
        if let value = item as? Data {
            data = value
        } else if let url = item as? URL, url.isFileURL,
                  let file = try? FileHandle(forReadingFrom: url) {
            defer { try? file.close() }
            guard let value = try? file.read(upToCount: 1_048_577) else { return nil }
            data = value
        } else { return nil }
        guard data.count <= 1_048_576 else { return nil }
        if data.starts(with: [0xFF,0xFE]) || data.starts(with: [0xFE,0xFF]) {
            return String(data: data, encoding: .utf16)
        }
        return String(data: data, encoding: .utf8)
    }

    private func presentText(_ text: String) {
        let host = UIHostingController(rootView: SelectionView(text: text, allowsReplacement: false) { [weak self] _ in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host)
        view.addSubview(host.view)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.didMove(toParent: self)
    }
}
