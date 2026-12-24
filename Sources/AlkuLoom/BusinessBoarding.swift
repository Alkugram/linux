import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Settings ▸ Telegram Business: Premium's page once more. Its only change is the ads switch, a setting of the account's own;
/// StarsTests checks that the other Premium files change nothing.
public extension StarsLibrary {
    /// Settings ▸ Telegram Business, the same page for subscribers: its rows open the business's own pages (`onBusiness`).
    internal static let businessDocument = "premium.boarding"
    func installBusinessPage(_ libraries: LoomLibraries) {
        installPremium(libraries, business: true, standalone: true)
        source(libraries, "premiumBoarding.state") { [weak self] _ in
            guard let self else { return .null }
            if !self.asksBusiness {
                self.asksBusiness = true
                self.loadBusinessPage()
            }
            return self.premiumRecord(business: true, standalone: true)
        }
        action(libraries, "premiumBoarding.openFeature") { me, args, _ in if let id = args.first?.asString { me.onBusiness(id) } }
        action(libraries, "premiumBoarding.toggleAds") { me, args, _ in
            let on = args.first?.isTruthy == true, before = me.showsAds
            me.showsAds = on
            me.setNeedsUpdate()
            me.account.client.send(TDObject("toggleHasSponsoredMessagesEnabled", ["has_sponsored_messages_enabled": on])) { [weak me] answer in
                guard let me, answer.type == "error" else { return }
                me.showsAds = before
                me.setNeedsUpdate()
                me.modals.toast(me.strings("UnknownError", fallback: "An error occurred, please try again later."))
            }
        }
    }

    /// Asks for what the business page shows.
    func loadBusinessPage() {
        loadPremium()
        guard let me = account.store.myId else { return }
        account.client.send(TDObject("getUserFullInfo", ["user_id": me])) { [weak self] info in
            guard let self, info.type == "userFullInfo" else { return }
            self.showsAds = info.bool("has_sponsored_messages_enabled")
            self.setNeedsUpdate()
        }
    }
}
