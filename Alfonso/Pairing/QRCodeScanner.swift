import AVFoundation
import UIKit

/// A live camera view that reads QR codes, for scanning a computer's pairing
/// code inside the app.
///
/// Pairing codes are read only here, never handed over by the system camera:
/// a code carries a one-time secret, and a URL scheme the app registered could
/// be claimed by any other installed app, which would then receive the secret.
///
/// It reports a code's text once and then stops reporting until `resume()`,
/// so a code held in view isn't read again while the app is acting on it.
final class QRCodeScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    /// Called on the main thread with the text of the first QR code seen.
    var onCode: ((String) -> Void)?
    /// Called on the main thread when the device has no camera the app can use.
    var onUnavailable: (() -> Void)?

    /// The capture session, touched only on `sessionQueue` once it is set up:
    /// `startRunning()` blocks for a noticeable time, so it must not run on
    /// the main thread, and the session isn't safe to use from two threads.
    private final class Session: @unchecked Sendable {
        let capture = AVCaptureSession()
    }

    private let session = Session()
    private let sessionQueue = DispatchQueue(label: "io.cortexkit.alfonso.qr-scanner")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var isReporting = true
    private var isConfigured = false
    private var wantsCapture = false
    #if DEBUG
    var fixtureCapture: ((Bool) -> Void)?
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityLabel = String(localized: .Pairing.scanCamera)
        #if DEBUG
        if fixtureCapture != nil {
            isConfigured = true
            return
        }
        #endif
        guard let camera = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: camera)
        else {
            reportUnavailable()
            return
        }
        let capture = session.capture
        let output = AVCaptureMetadataOutput()
        guard capture.canAddInput(input), capture.canAddOutput(output) else {
            reportUnavailable()
            return
        }
        capture.addInput(input)
        capture.addOutput(output)
        // The output lists the code types it can read only once it is part of
        // a session with a camera, so the type is set after adding it.
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: capture)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        previewLayer = preview
        isConfigured = true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    func setRunning(_ running: Bool) {
        guard isConfigured, wantsCapture != running else { return }
        wantsCapture = running
        #if DEBUG
        if let fixtureCapture {
            fixtureCapture(running)
            return
        }
        #endif
        let session = session
        sessionQueue.async {
            if running { session.capture.startRunning() }
            else { session.capture.stopRunning() }
        }
    }

    /// Reports the next code seen, after the last one was turned down.
    func resume() {
        isReporting = true
    }

    /// Report after containment finishes so the parent can remove the scanner
    /// without mutating its child hierarchy during view loading.
    private func reportUnavailable() {
        DispatchQueue.main.async { [weak self] in self?.onUnavailable?() }
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        let texts = metadataObjects.compactMap { object -> String? in
            guard let code = object as? AVMetadataMachineReadableCodeObject, code.type == .qr else { return nil }
            return code.stringValue
        }
        guard let text = texts.first else { return }
        // The delegate was set with the main queue, so this runs on the main
        // thread.
        MainActor.assumeIsolated {
            guard wantsCapture, isReporting else { return }
            isReporting = false
            onCode?(text)
        }
    }
}
