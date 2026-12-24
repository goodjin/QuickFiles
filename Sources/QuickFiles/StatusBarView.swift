import AppKit

/// The line under a file list: item count in a block, details, and how full the disk is.
final class StatusBarView: FillView {
    private let count = NSTextField(labelWithString: "")
    private let block = FillView(Theme.idleSelection)
    private let detail = NSTextField(labelWithString: "")
    private let free = NSTextField(labelWithString: "")
    private let meter = DiskMeterView()

    init(cancelButton: NSButton) {
        super.init(Theme.chromeInactive)
        count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        for label in [detail, free] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = Theme.dim
        }
        detail.lineBreakMode = .byTruncatingMiddle
        detail.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        detail.setContentHuggingPriority(.init(1), for: .horizontal)

        count.translatesAutoresizingMaskIntoConstraints = false
        block.addSubview(count)
        let stack = NSStackView(views: [block, detail, cancelButton, free, meter])
        stack.spacing = Theme.inset
        stack.edgeInsets.right = Theme.inset
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setClippingResistancePriority(.init(1), for: .horizontal)
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            block.heightAnchor.constraint(equalTo: stack.heightAnchor),
            count.leadingAnchor.constraint(equalTo: block.leadingAnchor, constant: Theme.inset),
            count.trailingAnchor.constraint(equalTo: block.trailingAnchor, constant: -Theme.inset),
            count.centerYAnchor.constraint(equalTo: block.centerYAnchor),
            meter.widthAnchor.constraint(equalToConstant: 48),
            meter.heightAnchor.constraint(equalToConstant: 6),
        ])
        isMarkedActive = false
    }

    required init?(coder: NSCoder) { fatalError() }

    var isMarkedActive = false {
        didSet {
            block.color = isMarkedActive ? Theme.accent : Theme.idleSelection
            count.textColor = isMarkedActive ? Theme.onAccent : Theme.text
        }
    }

    func update(count text: String, detail detailText: String) {
        count.stringValue = text
        detail.stringValue = detailText
    }

    func updateDisk(for folder: URL) {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeTotalCapacityKey])
        guard let available = values?.volumeAvailableCapacity, let total = values?.volumeTotalCapacity, total > 0 else {
            free.isHidden = true
            meter.isHidden = true
            return
        }
        free.isHidden = false
        meter.isHidden = false
        let size = ByteCountFormatter.string(fromByteCount: Int64(available), countStyle: .file)
        free.stringValue = "可用 \(size)"
        meter.used = 1 - CGFloat(available) / CGFloat(total)
        meter.toolTip = "已使用 \(Int(meter.used * 100))%"
    }
}

private final class DiskMeterView: NSView {
    var used: CGFloat = 0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        Theme.line.setFill()
        bounds.fill()
        (used > 0.9 ? NSColor.systemRed : Theme.dim).setFill()
        NSRect(x: 0, y: 0, width: bounds.width * used, height: bounds.height).fill()
    }
}
