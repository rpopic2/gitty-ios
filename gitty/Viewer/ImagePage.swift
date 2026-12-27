import ImageIO
import SwiftUI
import UIKit

/// A post's or a comment's image, to zoom into with two fingers or a double tap.
struct ImagePage: View {
    let model: ImageModel
    let stackDepth: Int
    let stackActions: StackActions?
    @State private var isBarHidden = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        BarPage(isHidden: $isBarHidden) {
            Group {
                if let image = model.image {
                    ZoomableImage(image: image, animation: model.animation)
                        .padding(.bottom, StackCaption<EmptyView>.height + 8)
                } else if let message = model.errorMessage {
                    ContentUnavailableView {
                        Label("Couldn’t Show the Image", systemImage: ImageModel.symbolName)
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Open in Browser") { openURL(model.url) }
                    }
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: .systemBackground))
        } bar: { isMenuOpen in
            StackCaption(depth: stackDepth, symbolImage: ImageModel.symbolName,
                         title: model.title, actions: stackActions, isMenuOpen: isMenuOpen) {}
        }
        .task { await Task { await model.load() }.value }
    }
}

/// Kept with its page.
@MainActor @Observable
final class ImageModel: StackPageContent {
    static let symbolName = "photo"

    let url: URL
    /// See `Reference.image`.
    let post: String
    let source: AnyHashable
    private(set) var image: UIImage?
    /// The file, if it's an animated one (GIF, APNG).
    private(set) var animation: Data?
    private(set) var errorMessage: String?
    private let projectID: String

    init(url: URL, post: String, projectID: String, source: AnyHashable) {
        self.url = url
        self.post = post
        self.projectID = projectID
        self.source = source
    }

    /// An attachment's address has no name.
    var title: String { url.pathExtension.isEmpty ? String(localized: "Image") : url.lastPathComponent }

    func load() async {
        guard image == nil, let link = await ProjectStore.shared.project(id: projectID)?.forgeLink,
              let service = link.forge.issues(of: link) else { return }
        do {
            let data = try await service.image(url, in: post)
            if let file = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(file) > 1 { animation = data }
            image = await UIImage(data: data)?.byPreparingForDisplay()
            errorMessage = image == nil ? String(localized: "It isn’t in a format gitty can show.") : nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let animation: Data?

    func makeUIView(context: Context) -> ZoomView { ZoomView(image: image, animation: animation) }
    func updateUIView(_ view: ZoomView, context: Context) {}
}

private final class ZoomView: UIScrollView, UIScrollViewDelegate {
    private let imageView: UIImageView
    private var fittedSize = CGSize.zero
    private let animation: Data?
    private var isAnimating = false

    init(image: UIImage, animation: Data?) {
        self.animation = animation
        imageView = UIImageView(image: image)
        super.init(frame: .zero)
        addSubview(imageView)
        contentSize = image.size
        contentInsetAdjustmentBehavior = .never
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        delegate = self
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { nil }

    /// Frame by frame: all of them decoded at once can take hundreds of megabytes. Only on screen.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !isAnimating, let animation else { return }
        isAnimating = true
        CGAnimateImageDataWithBlock(animation as CFData, nil) { [weak self] _, frame, stop in
            guard let self, window != nil else {
                stop.pointee = true
                self?.isAnimating = false
                return
            }
            imageView.image = UIImage(cgImage: frame)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // All of it at first, and again once the screen turns.
        if bounds.size != fittedSize, bounds.width > 0, bounds.height > 0, let size = imageView.image?.size {
            fittedSize = bounds.size
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            minimumZoomScale = scale
            maximumZoomScale = max(scale * 4, 1)
            zoomScale = scale
        }
        let inset = UIEdgeInsets(top: max(0, (bounds.height - contentSize.height) / 2),
                                 left: max(0, (bounds.width - contentSize.width) / 2), bottom: 0, right: 0)
        if contentInset != inset { contentInset = inset }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard zoomScale < minimumZoomScale * 1.01 else { return setZoomScale(minimumZoomScale, animated: true) }
        let scale = min(minimumZoomScale * 3, maximumZoomScale)
        let place = tap.location(in: imageView)
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: place.x - size.width / 2, y: place.y - size.height / 2, width: size.width, height: size.height),
             animated: true)
    }
}
