import Photos
import UIKit
import UserNotifications

enum AppPermission: CaseIterable, Hashable {
    case notifications, camera, microphone, speech, photos, localNetwork

    var title: String {
        switch self {
        case .notifications: String(localized: .Settings.setNotifications)
        case .camera: String(localized: .Settings.callCamera)
        case .microphone: String(localized: .Settings.permissionMicrophone)
        case .speech: String(localized: .Settings.permissionSpeech)
        case .photos: String(localized: .Settings.permissionPhotos)
        case .localNetwork: String(localized: .Settings.permissionLocalNetwork)
        }
    }

    var explanation: String {
        switch self {
        case .notifications: String(localized: .Settings.permissionNotificationsWhy)
        case .camera: String(localized: .Settings.permissionCameraWhy)
        case .microphone: String(localized: .Settings.permissionMicrophoneWhy)
        case .speech: String(localized: .Settings.permissionSpeechWhy)
        case .photos: String(localized: .Settings.permissionPhotosWhy)
        case .localNetwork: String(localized: .Settings.permissionLocalNetworkWhy)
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
        case .allowed: String(localized: .Settings.connRuleAllowed)
        case .notAllowed: String(localized: .Settings.connRuleNotAllowed)
        case .notAsked: String(localized: .Settings.permissionNotAsked)
        case .limited: String(localized: .Settings.permissionLimited)
        case .quiet: String(localized: .Settings.permissionQuiet)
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
