import MobileCoreServices
import UIKit

/// Zero-App-Group iOS 12–27 Share Extension forwarding shared text/SMS into Tether Host via `tetherhost://ingest`.
@objc(ShareViewController)
public final class ShareViewController: UIViewController {
    private let statusLabel = UILabel()
    private let previewLabel = UILabel()
    private let sendButton = UIButton(type: .system)
    private let cancelButton = UIButton(type: .system)
    private var extractedText: String = ""

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupUI()
        extractSharedText()
    }

    private func setupUI() {
        statusLabel.text = "Tether Host Share"
        statusLabel.textColor = .white
        statusLabel.font = UIFont.systemFont(ofSize: 18, weight: .semibold)
        statusLabel.textAlignment = .center

        previewLabel.textColor = .lightGray
        previewLabel.font = UIFont.systemFont(ofSize: 14)
        previewLabel.numberOfLines = 6
        previewLabel.textAlignment = .center

        if #available(iOS 15.0, *) {
            var cfg = UIButton.Configuration.filled()
            cfg.baseBackgroundColor = .white
            cfg.baseForegroundColor = .black
            cfg.cornerStyle = .medium
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
            cfg.title = "Forward to Tether Host"
            sendButton.configuration = cfg
        } else {
            sendButton.setTitle("Forward to Tether Host", for: .normal)
            sendButton.setTitleColor(.black, for: .normal)
            sendButton.backgroundColor = .white
            sendButton.layer.cornerRadius = 10
            sendButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        }
        sendButton.addTarget(self, action: #selector(forwardTapped), for: .touchUpInside)

        cancelButton.setTitle("Cancel", for: .normal)
        cancelButton.setTitleColor(.lightGray, for: .normal)
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)

        let stack = UIStackView(arrangedSubviews: [statusLabel, previewLabel, sendButton, cancelButton])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
    }

    private func extractSharedText() {
        guard let items = extensionContext?.inputItems as? [NSExtensionItem] else { return }
        let plainType = kUTTypePlainText as String
        for item in items {
            if let text = item.attributedContentText?.string, !text.isEmpty {
                extractedText = text
                previewLabel.text = text
                return
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(plainType) {
                    provider.loadItem(forTypeIdentifier: plainType, options: nil) { [weak self] obj, _ in
                        if let str = obj as? String {
                            DispatchQueue.main.async {
                                self?.extractedText = str
                                self?.previewLabel.text = str
                            }
                        }
                    }
                    return
                }
            }
        }
    }

    @objc private func forwardTapped() {
        let body = extractedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else {
            extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            return
        }
        var comps = URLComponents()
        comps.scheme = "tetherhost"
        comps.host = "ingest"
        comps.queryItems = [
            URLQueryItem(name: "from", value: "Share"),
            URLQueryItem(name: "body", value: body),
            URLQueryItem(name: "imessage", value: "0")
        ]
        if let url = comps.url {
            UIPasteboard.general.string = body
            extensionContext?.open(url, completionHandler: { [weak self] _ in
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            })
            return
        }
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    @objc private func cancelTapped() {
        extensionContext?.cancelRequest(withError: NSError(domain: "app.tether.host.share", code: 0, userInfo: nil))
    }
}
