import AVFoundation
import UIKit

/// The small self-view on a Gemini call with the camera on: the local
/// camera's whole picture, aspect-fit on black, with one Switch camera
/// target inside it. Only the front camera's preview is mirrored; what is
/// sent is never mirrored.
@MainActor
final class CallSelfView: UIView {
    static let regularSize = CGSize(width: 96, height: 72)
    static let compactSize = CGSize(width: 72, height: 54)
    static let switchTarget: CGFloat = 44
    static let cornerRadius: CGFloat = 12

    let switchButton = UIButton(type: .system)
    var onSwitch: (() -> Void)?

    var position = CallCameraPosition.back {
        didSet { switchButton.accessibilityValue = Self.name(position) }
    }

    private let previewView = PreviewView()
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var rotationDevice: AVCaptureDevice?
    private var mirrored = false

    private static func name(_ position: CallCameraPosition) -> String {
        position == .front ? String(localized: .Calls.callCameraFront) : String(localized: .Calls.callCameraBack)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.cornerRadius = Self.cornerRadius
        layer.cornerCurve = .continuous
        clipsToBounds = true
        previewView.isUserInteractionEnabled = false
        previewView.isAccessibilityElement = false
        previewView.previewLayer.videoGravity = .resizeAspect
        addSubview(previewView)
        let symbol = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        switchButton.setImage(UIImage(systemName: "arrow.triangle.2.circlepath.camera", withConfiguration: symbol),
                              for: .normal)
        switchButton.tintColor = .white
        switchButton.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        switchButton.layer.cornerRadius = Self.switchTarget / 2
        switchButton.accessibilityLabel = String(localized: .Calls.callSwitchCamera)
        switchButton.accessibilityValue = Self.name(position)
        switchButton.addAction(UIAction { [weak self] _ in self?.onSwitch?() }, for: .touchUpInside)
        addSubview(switchButton)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows `preview`, or black when it is nil.
    func show(_ preview: CallCameraPreview?) {
        let layer = previewView.previewLayer
        if layer.session !== preview?.session { layer.session = preview?.session }
        if rotationDevice !== preview?.device {
            rotationDevice = preview?.device
            rotation = preview.map { AVCaptureDevice.RotationCoordinator(device: $0.device, previewLayer: layer) }
        }
        mirrored = preview?.mirrored ?? false
        applyConnection()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        previewView.frame = bounds
        let target = Self.switchTarget
        // Inset from the trailing and bottom edges, as far as the tile allows.
        let inset = max(0, min(4, (bounds.height - target) / 2))
        switchButton.frame = CGRect(x: bounds.width - target - inset, y: bounds.height - target - inset,
                                    width: target, height: target)
        applyConnection()
    }

    /// The preview connection appears only once capture has its camera, so
    /// this runs again at each update and layout.
    private func applyConnection() {
        guard let connection = previewView.previewLayer.connection else { return }
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        if let angle = rotation?.videoRotationAngleForHorizonLevelPreview, connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    private final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        // The layer class above guarantees this cast.
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
