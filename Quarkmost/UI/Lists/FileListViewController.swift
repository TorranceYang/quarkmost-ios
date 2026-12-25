import UIKit

/// Files as a grid of previews (search results, channel files): pictures, video frames, the first
/// page of documents. Tap opens or plays the file.
final class FileListViewController: UIViewController, UICollectionViewDelegate {
    private let loader: () async throws -> [FileInfo]
    private let emptyText: String
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<Int, FileInfo>!

    init(emptyText: String, loader: @escaping () async throws -> [FileInfo]) {
        self.loader = loader
        self.emptyText = emptyText
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.current.centerChannelBg
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: Self.makeLayout())
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.delegate = self
        view.addSubview(collectionView)
        let cell = UICollectionView.CellRegistration<FileTileCell, FileInfo> { cell, _, file in
            cell.configure(file, theme: Theme.current)
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { cv, indexPath, file in
            cv.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: file)
        }
        load()
    }

    private static func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, env in
            let side: CGFloat = 16, gap: CGFloat = 12
            let width = env.container.effectiveContentSize.width - side * 2
            // Two across on a phone, more on wider screens.
            let columns = max(2, Int((width + gap) / (180 + gap)))
            let tile = (width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            let height = NSCollectionLayoutDimension.absolute((tile * 0.75).rounded() + FileTileCell.captionHeight)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)),
                                                                heightDimension: height))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: height),
                repeatingSubitem: item, count: columns)
            group.interItemSpacing = .fixed(gap)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = gap
            section.contentInsets = .init(top: side, leading: side, bottom: side, trailing: side)
            return section
        }
    }

    private func load() {
        contentUnavailableConfiguration = UIContentUnavailableConfiguration.loading()
        Task {
            var seen = Set<String>()
            let items = ((try? await loader()) ?? []).filter { seen.insert($0.id).inserted }
            var snapshot = NSDiffableDataSourceSnapshot<Int, FileInfo>()
            snapshot.appendSections([0])
            snapshot.appendItems(items)
            await dataSource.apply(snapshot, animatingDifferences: false)
            if items.isEmpty {
                var config = UIContentUnavailableConfiguration.empty()
                config.image = CompassIcon.image("file-text-outline", size: 64)
                config.imageProperties.tintColor = Theme.current.buttonBg.opacity(0.48)
                config.text = emptyText
                config.textProperties.color = Theme.current.centerChannelColor
                config.textProperties.font = Typography.style(.heading, 300).font
                contentUnavailableConfiguration = config
            } else {
                contentUnavailableConfiguration = nil
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let file = dataSource.itemIdentifier(for: indexPath) else { return }
        if file.mimeType.hasPrefix("image/") {
            present(GalleryViewController(urls: [ImageLoader.fileURL(fileId: file.id)], startIndex: 0, author: file.name), animated: true)
        } else if file.mimeType.hasPrefix("video/") {
            VideoPlayer.play(ImageLoader.fileURL(fileId: file.id), from: self)
        } else {
            FilePreviewer.open(file, from: self)
        }
    }
}

/// One file: its preview (or type icon), then name and "TYPE size".
final class FileTileCell: UICollectionViewCell {
    static let captionHeight: CGFloat = 46

    private let preview = UIImageView()
    private let icon = UIImageView()
    private let playBadge = UIImageView(image: CompassIcon.image("play", size: 28))
    private let badge = DurationBadge()
    private let nameLabel = UILabel()
    private let infoLabel = UILabel()
    private var file: FileInfo?
    private var loadedSize: CGSize = .zero
    private var task: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        preview.layer.cornerRadius = 8
        preview.layer.borderWidth = 1
        preview.clipsToBounds = true
        icon.contentMode = .center
        playBadge.tintColor = .white
        playBadge.contentMode = .center
        playBadge.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        playBadge.layer.cornerRadius = 20
        playBadge.layer.masksToBounds = true
        [preview, icon, playBadge, badge, nameLabel, infoLabel].forEach(contentView.addSubview)
        isAccessibilityElement = true
        accessibilityTraits = .button
        NotificationCenter.default.addObserver(forName: AudioPlayback.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateIcon() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isHighlighted: Bool { didSet { contentView.alpha = isHighlighted ? 0.6 : 1 } }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        task = nil
    }

    func configure(_ file: FileInfo, theme: Theme) {
        self.file = file
        task?.cancel()
        loadedSize = .zero
        preview.image = nil
        preview.backgroundColor = theme.centerChannelColor.blended(over: theme.centerChannelBg, opacity: 0.04)
        preview.layer.borderColor = theme.centerChannelColor.opacity(0.12).cgColor
        nameLabel.attributedText = NSAttributedString(string: file.name, attributes:
            Typography.style(.body, 100, .semibold, scaled: false).attributes(color: theme.centerChannelColor))
        nameLabel.lineBreakMode = .byTruncatingMiddle
        let info = "\(file.extension.uppercased()) \(formatFileSize(file.size))"
        infoLabel.attributedText = NSAttributedString(string: info, attributes:
            Typography.style(.body, 75, scaled: false).attributes(color: theme.centerChannelColor.opacity(0.64)))
        accessibilityLabel = "\(file.name), \(info)"
        updateIcon()
        updateBadges()
        setNeedsLayout()
    }

    private func updateIcon() {
        guard let file else { return }
        icon.isHidden = preview.image != nil
        if file.mimeType.hasPrefix("audio/") {
            icon.image = CompassIcon.image(AudioPlayback.shared.playingFileId == file.id ? "pause" : "play", size: 48)
            icon.tintColor = Theme.current.buttonBg
        } else {
            icon.image = CompassIcon.image(FileCardView.iconName(file), size: 48)
            icon.tintColor = FileCardView.iconColor(file, Theme.current)
        }
    }

    private func updateBadges() {
        guard let file else { return }
        let isVideo = file.mimeType.hasPrefix("video/")
        playBadge.isHidden = !isVideo || preview.image == nil
        let seconds = isVideo ? VideoThumbnails.shared.info(fileId: file.id) : nil
        badge.text = file.mimeType == "image/gif" ? "GIF" : seconds.flatMap { $0.seconds > 0 ? $0.durationText : nil }
        badge.isHidden = badge.text == nil
        setNeedsLayout()
    }

    private static func previewURL(_ file: FileInfo) -> URL? {
        if file.mimeType.hasPrefix("image/") {
            return file.hasPreviewImage == true ? ImageLoader.filePreviewURL(fileId: file.id) : ImageLoader.fileURL(fileId: file.id)
        }
        if file.mimeType.hasPrefix("video/") { return VideoThumbnails.thumbnailURL(fileId: file.id) }
        return DocumentThumbnails.thumbnailURL(file)
    }

    /// Loads once the tile's size is known: images are decoded at exactly that size.
    private func loadPreview() {
        let size = preview.bounds.size
        guard let file, size.width > 0, size != loadedSize else { return }
        loadedSize = size
        task?.cancel()
        guard let url = Self.previewURL(file) else { return }
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        if let hit = ImageLoader.shared.cached(url, size: size, scale: scale, cornerRadius: 0) {
            show(hit)
            return
        }
        task = Task { [weak self] in
            guard let image = await ImageLoader.shared.image(url, size: size, scale: scale, cornerRadius: 0),
                  !Task.isCancelled, let self, self.file?.id == file.id else { return }
            show(image)
        }
    }

    private func show(_ image: UIImage) {
        preview.image = image
        updateIcon()
        updateBadges()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        preview.frame = CGRect(x: 0, y: 0, width: b.width, height: b.height - Self.captionHeight)
        icon.frame = preview.frame
        playBadge.frame = CGRect(x: preview.frame.midX - 20, y: preview.frame.midY - 20, width: 40, height: 40)
        let size = badge.intrinsicContentSize
        badge.frame = CGRect(x: preview.frame.maxX - size.width - 8, y: preview.frame.maxY - size.height - 8,
                             width: size.width, height: size.height)
        nameLabel.frame = CGRect(x: 2, y: preview.frame.maxY + 6, width: b.width - 4, height: 20)
        infoLabel.frame = CGRect(x: 2, y: preview.frame.maxY + 26, width: b.width - 4, height: 16)
        loadPreview()
    }
}
