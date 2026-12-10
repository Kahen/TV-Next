import AVKit
import SwiftUI

enum NativePictureFit: String {
    case fit, stretch, crop

    var title: String {
        switch self {
        case .fit: return "适应"
        case .stretch: return "拉伸"
        case .crop: return "裁切"
        }
    }

    var next: Self {
        switch self {
        case .fit: return .stretch
        case .stretch: return .crop
        case .crop: return .fit
        }
    }

    var captionFit: CaptionVideoFit {
        switch self {
        case .fit: return .fit
        case .stretch: return .stretch
        case .crop: return .crop
        }
    }

    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .stretch: return .resize
        case .crop: return .resizeAspectFill
        }
    }
}

/// Standard AVKit controls expose supported device features, including user-initiated PiP.
/// SwiftUI captions/danmaku stay on the inline/fullscreen surface; they are not burned into PiP.
struct NativePlayerView: UIViewControllerRepresentable {
    @ObservedObject var library: MediaLibraryStore
    var pictureFit: NativePictureFit
    var onRestore: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(library: library, onRestore: onRestore) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = displayPlayer
        controller.videoGravity = pictureFit.gravity
        controller.delegate = context.coordinator
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        controller.updatesNowPlayingInfoCenter = false
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== displayPlayer { controller.player = displayPlayer }
        if controller.videoGravity != pictureFit.gravity { controller.videoGravity = pictureFit.gravity }
        context.coordinator.onRestore = onRestore
    }

    private var displayPlayer: AVPlayer? {
        library.applicationInBackground && library.backgroundPlaybackEnabled && !library.pictureInPictureActive ? nil : library.player
    }

    @MainActor
    final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
        let library: MediaLibraryStore
        var onRestore: () -> Void
        init(library: MediaLibraryStore, onRestore: @escaping () -> Void) {
            self.library = library
            self.onRestore = onRestore
        }

        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            // The background transition can precede didStart; protect an explicit PiP transition.
            library.setPictureInPictureActive(true)
        }
        func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            library.setPictureInPictureActive(false, appIsBackground: UIApplication.shared.applicationState == .background)
        }
        func playerViewController(_ playerViewController: AVPlayerViewController, failedToStartPictureInPictureWithError error: Error) {
            library.setPictureInPictureActive(false, appIsBackground: UIApplication.shared.applicationState == .background)
        }
        func playerViewController(_ playerViewController: AVPlayerViewController,
                                  restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
            onRestore()
            completionHandler(true)
        }
    }
}
