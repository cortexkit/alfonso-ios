import UIKit

/// An ask with a known source is read only from the computer that supplied it.
final class RoomVerifiedAskScreen: AskRecordScreen {
    init(requestID: String, client: any ManagementClient, computerName: String, environment: AppEnvironment,
         activity: UserActivityMonitor, sceneState: UIScene.ActivationState, navigator: ScreenNavigator? = nil,
         openHire: OpenHiringForm? = nil) {
        super.init(requestID: requestID, engine: AskListViewModel(client: client, askDrafts: environment.askDrafts), computerNames: [computerName],
                   environment: environment, activity: activity, sceneState: sceneState, navigator: navigator, openHire: openHire)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }
}
