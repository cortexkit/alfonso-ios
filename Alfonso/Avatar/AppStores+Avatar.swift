import Foundation

extension AppStores {
    @MainActor var pageGreetings: AgentPageGreetings { mainStore { AgentPageGreetings(defaults: settings) } }
    @MainActor var robotSettings: AgentPageRobotSettings { mainStore { AgentPageRobotSettings(defaults: settings) } }

    var avatarFailures: AvatarRenderDiagnosticLog { store { AvatarRenderDiagnosticLog(directory: places.own) } }
    var avatarGenomes: AvatarGenomeDiskStore { AvatarGenomeDiskStore(directory: places.avatarGenomes) }
}
