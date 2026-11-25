import FlypeCore
import UIKit

/// The emoji pages laid out like the native keyboard: the search field on top, a grid scrolling sideways from edge to
/// edge, and the way back to the letters, the pages and Delete along the bottom.
final class EmojiKeyboardView: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var onSelect: ((String) -> Void)?
    var onLetters: (() -> Void)?
    var onSearch: (() -> Void)?
    var recentEmoji: (() -> [String])?
    let deleteButton = UIButton(type: .system)
    /// Devices without the system's own switcher need a way to the next keyboard here too.
    let globeButton = UIButton(type: .system)
    var showsGlobe = false { didSet { globeButton.isHidden = !showsGlobe } }

    private var pages: [EmojiCatalog.Page] = []
    private let layout = EmojiGridLayout()
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
    /// The round mark behind the page shown, as on the native keyboard.
    private let selectionMark = UIView()
    private let searchField = UIControl()
    private let lettersButton = UIButton(type: .system)
    private let categories = UIStackView()
    private var categoryButtons: [(EmojiCatalog.Category, UIButton)] = []
    private var shownCategory: EmojiCatalog.Category?
    /// Set while the recent page is on screen: it changes when it is out of sight, not under the finger.
    private var recentIsStale = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        // Only looks like a field: the keyboard cannot type into itself, so a tap switches to the letters.
        searchField.backgroundColor = KeyboardKeyAppearance.characterSurface
        searchField.layer.cornerRadius = 18
        searchField.layer.cornerCurve = .continuous
        searchField.isAccessibilityElement = true
        searchField.accessibilityLabel = L10n.text("Emoji suchen")
        searchField.accessibilityTraits = [.button, .searchField]
        let magnifier = UIImageView(
            image: UIImage(
                systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17)))
        magnifier.tintColor = .secondaryLabel
        let placeholder = UILabel()
        placeholder.text = L10n.text("Emoji suchen")
        placeholder.font = .systemFont(ofSize: 17)
        placeholder.textColor = .secondaryLabel
        let searchContent = UIStackView(arrangedSubviews: [magnifier, placeholder])
        searchContent.spacing = 6
        searchContent.alignment = .center
        searchContent.isUserInteractionEnabled = false
        searchContent.translatesAutoresizingMaskIntoConstraints = false
        searchField.addSubview(searchContent)
        NSLayoutConstraint.activate([
            searchContent.leadingAnchor.constraint(equalTo: searchField.leadingAnchor, constant: 12),
            searchContent.trailingAnchor.constraint(lessThanOrEqualTo: searchField.trailingAnchor, constant: -10),
            searchContent.centerYAnchor.constraint(equalTo: searchField.centerYAnchor),
        ])
        searchField.addAction(UIAction { [weak self] _ in self?.onSearch?() }, for: .touchUpInside)
        searchField.addAction(UIAction { _ in UIDevice.current.playInputClick() }, for: .touchDown)

        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0
        grid.backgroundColor = .clear
        grid.showsHorizontalScrollIndicator = false
        // The keyboard sits on the bottom edge, so automatic safe-area insets would cost a row.
        grid.contentInsetAdjustmentBehavior = .never
        // No bar covers the grid, so the system's soft edges would only blur the outer emoji.
        for edge in [grid.topEdgeEffect, grid.bottomEdgeEffect, grid.leftEdgeEffect, grid.rightEdgeEffect] {
            edge.isHidden = true
        }
        grid.dataSource = self
        grid.delegate = self
        grid.register(EmojiCell.self, forCellWithReuseIdentifier: EmojiCell.identifier)

        lettersButton.setTitle("ABC", for: .normal)
        lettersButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .medium)
        lettersButton.tintColor = KeyboardKeyAppearance.foreground
        lettersButton.addAction(UIAction { [weak self] _ in self?.onLetters?() }, for: .touchUpInside)
        lettersButton.addAction(UIAction { _ in UIDevice.current.playInputClick() }, for: .touchDown)

        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.tintColor = KeyboardKeyAppearance.foreground
        globeButton.accessibilityLabel = L10n.text("Nächste Tastatur")
        globeButton.isHidden = true

        deleteButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        deleteButton.tintColor = KeyboardKeyAppearance.foreground
        deleteButton.accessibilityLabel = L10n.text("Löschen")
        deleteButton.addAction(UIAction { _ in UIDevice.current.playInputClick() }, for: .touchDown)

        categories.axis = .horizontal
        categories.distribution = .fillEqually
        selectionMark.backgroundColor = .tertiarySystemFill
        selectionMark.isUserInteractionEnabled = false
        selectionMark.isHidden = true
        categories.addSubview(selectionMark)
        let bottom = UIStackView(arrangedSubviews: [lettersButton, globeButton, categories, deleteButton])
        bottom.axis = .horizontal
        bottom.spacing = 4

        for view in [searchField, grid, bottom] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        // A hidden globe collapses in the stack, so its width must give way.
        let globeWidth = globeButton.widthAnchor.constraint(equalToConstant: 40)
        globeWidth.priority = .init(999)
        globeWidth.isActive = true
        // The view spans the whole keyboard, so the grid runs to the screen's edges while the rest keeps a margin.
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.sideMargin),
            searchField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.sideMargin),
            searchField.heightAnchor.constraint(equalToConstant: 36),
            grid.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            grid.leadingAnchor.constraint(equalTo: leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottom.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 2),
            bottom.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.sideMargin),
            bottom.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.sideMargin),
            bottom.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            bottom.heightAnchor.constraint(equalToConstant: 38),
            lettersButton.widthAnchor.constraint(equalToConstant: 48),
            deleteButton.widthAnchor.constraint(equalToConstant: 48),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Matches the letters' margin, so the field and the bar line up with the keys.
    static let sideMargin: CGFloat = 10

    override func layoutSubviews() {
        super.layoutSubviews()
        placeSelectionMark()
    }

    private func placeSelectionMark() {
        guard let button = categoryButtons.first(where: { $0.0 == shownCategory })?.1 else {
            selectionMark.isHidden = true
            return
        }
        categories.layoutIfNeeded()
        let side: CGFloat = 32
        selectionMark.isHidden = false
        selectionMark.layer.cornerRadius = side / 2
        selectionMark.frame = CGRect(
            x: button.frame.midX - side / 2, y: button.frame.midY - side / 2, width: side, height: side)
        categories.sendSubviewToBack(selectionMark)
    }

    /// Loads the recently used emoji again and starts at the first page, as the native keyboard does.
    func reload() {
        recentIsStale = false
        pages = EmojiCatalog.pages(recentEmoji: recentEmoji?() ?? [])
        rebuildCategoryButtons()
        grid.reloadData()
        layoutIfNeeded()
        grid.layoutIfNeeded()
        grid.setContentOffset(.zero, animated: false)
        showCategory(pages.first?.category)
    }

    /// Takes in what was just sent, keeping the page in view where it is.
    func refreshRecent() {
        let visible = Set(grid.indexPathsForVisibleItems.map { pages[$0.section].category })
        guard !visible.contains(.recent) else {
            recentIsStale = true
            return
        }
        updateRecent(keepingPosition: true)
    }

    private func updateRecent(keepingPosition: Bool) {
        recentIsStale = false
        let updated = EmojiCatalog.pages(recentEmoji: recentEmoji?() ?? [])
        guard updated.map(\.emoji) != pages.map(\.emoji) else { return }
        let anchor = shownCategory
        let before = anchor.flatMap(start(of:))
        let offset = grid.contentOffset.x
        pages = updated
        rebuildCategoryButtons()
        grid.reloadData()
        grid.layoutIfNeeded()
        guard keepingPosition else { return }
        // The recent page can appear or grow in front, so the grid moves by as much to stay put.
        let shift = (anchor.flatMap(start(of:)) ?? 0) - (before ?? 0)
        let maxOffset = max(0, grid.contentSize.width - grid.bounds.width)
        grid.setContentOffset(CGPoint(x: min(max(0, offset + shift), maxOffset), y: 0), animated: false)
        showCategory(anchor)
    }

    private func start(of category: EmojiCatalog.Category) -> CGFloat? {
        guard let section = pages.firstIndex(where: { $0.category == category }) else { return nil }
        return layout.layoutAttributesForItem(at: IndexPath(item: 0, section: section))?.frame.minX
    }

    private func rebuildCategoryButtons() {
        for (_, button) in categoryButtons { button.removeFromSuperview() }
        // New buttons carry no selection yet, so the shown page has to be marked again.
        shownCategory = nil
        categoryButtons = pages.map { page in
            let button = UIButton(type: .system)
            button.setImage(
                UIImage(
                    systemName: page.category.symbol,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .regular)),
                for: .normal)
            button.accessibilityLabel = page.category.title
            button.addAction(
                UIAction { [weak self] _ in self?.scroll(to: page.category) }, for: .touchUpInside)
            button.addAction(UIAction { _ in UIDevice.current.playInputClick() }, for: .touchDown)
            categories.addArrangedSubview(button)
            return (page.category, button)
        }
    }

    private func scroll(to category: EmojiCatalog.Category) {
        // The grid jumps anyway, so the recent page can catch up now.
        if recentIsStale { updateRecent(keepingPosition: false) }
        guard let section = pages.firstIndex(where: { $0.category == category }) else { return }
        if section == 0 {
            grid.setContentOffset(.zero, animated: false)
        } else if let frame = layout.layoutAttributesForItem(at: IndexPath(item: 0, section: section))?.frame {
            let maxOffset = max(0, grid.contentSize.width - grid.bounds.width)
            let offset = min(frame.minX - 7, maxOffset)
            grid.setContentOffset(CGPoint(x: offset, y: 0), animated: false)
        }
        showCategory(category)
    }

    private func showCategory(_ category: EmojiCatalog.Category?) {
        guard let category, category != shownCategory else { return }
        shownCategory = category
        for (value, button) in categoryButtons {
            let selected = value == category
            button.tintColor = selected ? KeyboardKeyAppearance.foreground : .secondaryLabel
            button.accessibilityTraits = selected ? [.button, .selected] : .button
        }
        placeSelectionMark()
    }

    /// The page whose emoji fill the left edge is the one marked in the bar, as on the native keyboard.
    private func updateShownCategory() {
        let probe = CGPoint(x: grid.contentOffset.x + 20, y: grid.bounds.height / 2)
        if let path = grid.indexPathForItem(at: probe) ?? grid.indexPathsForVisibleItems.min() {
            showCategory(pages[path.section].category)
        }
    }

    // MARK: Grid

    func numberOfSections(in collectionView: UICollectionView) -> Int { pages.count }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        pages[section].emoji.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath)
        -> UICollectionViewCell
    {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: EmojiCell.identifier, for: indexPath)
        if let cell = cell as? EmojiCell { cell.emoji = pages[indexPath.section].emoji[indexPath.item] }
        return cell
    }

    func collectionView(
        _ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
        sizeForItemAt indexPath: IndexPath
    ) -> CGSize {
        // Close together, so the emoji fill the grid rather than the gaps.
        CGSize(width: cellSide + 2, height: cellSide)
    }

    func collectionView(
        _ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
        insetForSectionAt section: Int
    ) -> UIEdgeInsets {
        // Leftover height is split above and below, so each page's columns stay aligned.
        let rows = rowCount
        let vertical = max(0, floor((collectionView.bounds.height - CGFloat(rows) * cellSide) / 2))
        return UIEdgeInsets(top: vertical, left: 7, bottom: vertical, right: 7)
    }

    func collectionView(_ collectionView: UICollectionView, didHighlightItemAt indexPath: IndexPath) {
        UIDevice.current.playInputClick()
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        onSelect?(pages[indexPath.section].emoji[indexPath.item])
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateShownCategory() }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if recentIsStale { refreshRecent() }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate, recentIsStale { refreshRecent() }
    }

    /// Four rows, as on the native keyboard.
    private let rowCount = 4
    private var cellSide: CGFloat {
        guard grid.bounds.height > 0 else { return 40 }
        return floor(grid.bounds.height / CGFloat(rowCount))
    }
}

/// Cell sizes follow the grid's height, which changes with the word row and the keyboard's own height.
private final class EmojiGridLayout: UICollectionViewFlowLayout {
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        newBounds.height != collectionView?.bounds.height || super.shouldInvalidateLayout(forBoundsChange: newBounds)
    }

    /// A bounds change alone keeps the cached cell sizes, so the new height would not reach them.
    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        if let context = context as? UICollectionViewFlowLayoutInvalidationContext,
            newBounds.height != collectionView?.bounds.height
        {
            context.invalidateFlowLayoutDelegateMetrics = true
        }
        return context
    }
}

/// One emoji, drawn slightly larger than on the native keyboard.
final class EmojiCell: UICollectionViewCell {
    static let identifier = "emoji"
    private let label = UILabel()

    var emoji = "" {
        didSet {
            label.text = emoji
            accessibilityLabel = emoji
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        contentView.addSubview(label)
        selectedBackgroundView = nil
        contentView.layer.cornerRadius = 8
        contentView.layer.cornerCurve = .continuous
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
        label.font = .systemFont(ofSize: min(34, floor(bounds.height * 0.84)))
    }

    override var isHighlighted: Bool {
        didSet { contentView.backgroundColor = isHighlighted ? KeyboardKeyAppearance.pressedSurface : .clear }
    }
}
