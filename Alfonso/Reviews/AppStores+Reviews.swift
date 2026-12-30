import Foundation

extension AppStores {
    @MainActor var reviewsViewed: ReviewViewedStore { mainStore { ReviewViewedStore(defaults: settings) } }

    @MainActor var reviews: ReviewServices {
        mainStore {
            ReviewServices(
                drafts: try? ReviewDraftStore(url: places.reviewDrafts), reads: try? ReviewReadStore(url: places.reviewReads),
                viewed: reviewsViewed, settings: settings)
        }
    }
}
