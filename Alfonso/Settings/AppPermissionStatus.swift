import Photos
import UIKit
import UserNotifications

enum AppPermission: CaseIterable, Hashable {
    case notifications, camera, microphone, speech, photos, localNetwork

    var title: String {
        switch self {
        case .notifications: "Notifications"
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .speech: "Speech recognition"
        case .photos: "Photos"
        case .localNetwork: "Local network"
        }
    }

    var explanation: String {
        switch self {
        case .notifications: "Asks, approvals and replies while the app is closed"
        case .camera: "Scanning a computer's pairing code"
        case .microphone: "Voice messages and calls"
        case .speech: "Turning voice messages into text on this phone"
        case .photos: "Sending photos from your library"
        case .localNetwork: "Finding paired computers on Wi-Fi"
        }
    }

    enum Action: Equatable { case allow, openSettings }

    func action(for state: AppPermissionStatus?) -> Action? {
        if self == .localNetwork || state == .notAllowed { return .openSettings }
        if state == .notAsked { return .allow }
        return nil
    }
}

enum AppPermissionStatus: Equatable {
    case allowed, notAllowed, notAsked, limited, quiet

    var title: String {
        switch self {
        case .allowed: "Allowed"
        case .notAllowed: "Not allowed"
        case .notAsked: "Not asked yet"
        case .limited: "Limited"
        case .quiet: "Delivered quietly"
        }
    }

    init(notifications: UNAuthorizationStatus) {
        switch notifications {
        case .authorized, .ephemeral: self = .allowed
        case .provisional: self = .quiet
        case .notDetermined: self = .notAsked
        case .denied: self = .notAllowed
        @unknown default: self = .notAllowed
        }
    }

    init(camera: CameraAccess) {
        switch camera {
        case .allowed: self = .allowed
        case .denied: self = .notAllowed
        case .notAsked: self = .notAsked
        }
    }

    init(voice: VoicePermissions.State) {
        switch voice {
        case .granted: self = .allowed
        case .denied: self = .notAllowed
        case .undetermined: self = .notAsked
        }
    }

    init(photos: PHAuthorizationStatus) {
        switch photos {
        case .authorized: self = .allowed
        case .limited: self = .limited
        case .notDetermined: self = .notAsked
        case .denied, .restricted: self = .notAllowed
        @unknown default: self = .notAllowed
        }
    }
}

typealias AppPermissionStatuses = [AppPermission: AppPermissionStatus]

@MainActor
struct AppPermissionAccess {
    let read: @MainActor () async -> AppPermissionStatuses
    let request: @MainActor (AppPermission) async -> Void
    let openSettings: @MainActor () -> Void

    static let live = AppPermissionAccess(read: {
        let notifications = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return [
            .notifications: .init(notifications: notifications),
            .camera: .init(camera: CameraAccess.current),
            .microphone: .init(voice: VoicePermissions.microphone),
            .speech: .init(voice: VoicePermissions.speech),
            .photos: .init(photos: SystemPhotoLibraryAuthorization().status()),
        ]
    }, request: { permission in
        switch permission {
        case .notifications: _ = await PushRegistrationProbe.run()
        case .camera: _ = await CameraAccess.request()
        case .microphone: _ = await VoicePermissions.requestMicrophone()
        case .speech: _ = await VoicePermissions.requestSpeech()
        case .photos: _ = await SystemPhotoLibraryAuthorization().request()
        case .localNetwork: break
        }
    }, openSettings: {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    })
}
