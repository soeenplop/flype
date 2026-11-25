import FlypeCore
import UIKit

/// The rows above the letters while searching for emoji, as on the native keyboard: the query in a field that the
/// keyboard's own keys fill, and the matches in a strip below it.
final class EmojiSearchBar: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    static let height: CGFloat = 90
    var onSelect: ((String) -> Void)?
    var onClear: (() -> Void)?

    private var results: [String] = []
    private let layout = UICollectionViewFlowLayout()
    private lazy var strip = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private let emptyLabel = UILabel()
    private let field = UIView()
    private let queryLabel = UILabel()
    private let caret = UIView()
    private let clearButton = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        strip.backgroundColor = .clear
        strip.showsHorizontalScrollIndicator = false
        strip.contentInsetAdjustmentBehavior = .never
        for edge in [strip.topEdgeEffect, strip.bottomEdgeEffect, strip.leftEdgeEffect, strip.rightEdgeEffect] {
            edge.isHidden = true
        }
        strip.dataSource = self
        strip.delegate = self
        strip.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.identifier)

        emptyLabel.text = L10n.text("Keine Emoji gefunden")
        emptyLabel.font = .systemFont(ofSize: 15)
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true

        field.backgroundColor = KeyboardKeyAppearance.characterSurface
        field.layer.cornerRadius = 19
        field.layer.cornerCurve = .continuous
        field.isAccessibilityElement = true
        field.accessibilityTraits = .searchField
        let magnifier = UIImageView(
            image: UIImage(
                systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17)))
        magnifier.tintColor = .secondaryLabel
        magnifier.setContentHuggingPriority(.required, for: .horizontal)
        queryLabel.font = .systemFont(ofSize: 17)
        queryLabel.lineBreakMode = .byTruncatingHead
        queryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        caret.backgroundColor = .tintColor
        caret.layer.cornerRadius = 1
        clearButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        clearButton.tintColor = .tertiaryLabel
        clearButton.accessibilityLabel = L10n.text("Suche löschen")
        clearButton.addAction(UIAction { [weak self] _ in self?.onClear?() }, for: .touchUpInside)
        clearButton.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let content = UIStackView(arrangedSubviews: [magnifier, queryLabel, caret, spacer, clearButton])
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = 6
        content.setCustomSpacing(1, after: queryLabel)

        for view in [strip, emptyLabel, field] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        field.addSubview(content)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: topAnchor),
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.heightAnchor.constraint(equalToConstant: 38),
            strip.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 6),
            strip.leadingAnchor.constraint(equalTo: leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: trailingAnchor),
            strip.heightAnchor.constraint(equalToConstant: 46),
            emptyLabel.centerXAnchor.constraint(equalTo: strip.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: strip.centerYAnchor),
            content.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -6),
            content.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            caret.widthAnchor.constraint(equalToConstant: 2),
            caret.heightAnchor.constraint(equalToConstant: 20),
            clearButton.widthAnchor.constraint(equalToConstant: 28),
            clearButton.heightAnchor.constraint(equalToConstant: 28),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Without a query the strip holds the recently used emoji, so the most likely ones stay in reach.
    func update(query: String, results: [String]) {
        let placeholder = query.isEmpty
        queryLabel.text = placeholder ? L10n.text("Emoji suchen") : query
        queryLabel.textColor = placeholder ? .secondaryLabel : .label
        field.accessibilityLabel = L10n.text("Emoji suchen")
        field.accessibilityValue = query
        clearButton.isHidden = placeholder
        // The caret sits after the text, or in front of the placeholder like in an empty field.
        if let content = caret.superview as? UIStackView {
            content.removeArrangedSubview(caret)
            content.insertArrangedSubview(caret, at: placeholder ? 1 : 2)
            content.setCustomSpacing(placeholder ? 1 : 6, after: caret)
            content.setCustomSpacing(placeholder ? 6 : 1, after: queryLabel)
        }
        let changed = results != self.results
        self.results = results
        emptyLabel.isHidden = !results.isEmpty || placeholder
        guard changed else { return }
        strip.reloadData()
        strip.setContentOffset(.zero, animated: false)
    }

    /// The caret blinks only while the bar is on screen.
    func setActive(_ active: Bool) {
        caret.layer.removeAllAnimations()
        guard active, !UIAccessibility.isReduceMotionEnabled else { return }
        let blink = CABasicAnimation(keyPath: "opacity")
        blink.fromValue = 1
        blink.toValue = 0
        blink.duration = 0.5
        blink.autoreverses = true
        blink.repeatCount = .infinity
        blink.timingFunction = CAMediaTimingFunction(name: .easeIn)
        caret.layer.add(blink, forKey: "blink")
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        results.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath)
        -> UICollectionViewCell
    {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: EmojiCell.identifier, for: indexPath)
        if let cell = cell as? EmojiCell { cell.emoji = results[indexPath.item] }
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        // As close together as on the pages.
        CGSize(width: 46, height: collectionView.bounds.height)
    }

    func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        UIDevice.current.playInputClick()
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        onSelect?(results[indexPath.item])
    }
}
