import Foundation
import XCTest
@testable import CodexNotch

@MainActor
final class ResetAccountReceiptUITests: XCTestCase {
    func testEmptyHomeKeepsElapsedFooterForTodaysAccountCredit() async {
        let grant = AccountResetReceipt(grantedAt: Date(timeIntervalSince1970: 1_780_000_000))
        let presentation = ResetTopPresentation.make(
            pending: [], records: [], now: grant.grantedAt.addingTimeInterval(60), accountReceipt: grant)
        let noDelivery = ResetAnnouncementEntriesView.height(
            timedCount: 0, hasUndated: false, hasDelivery: false)
        let withDelivery = ResetAnnouncementEntriesView.height(
            timedCount: 0, hasUndated: false, hasDelivery: true)

        XCTAssertEqual(presentation.latestDeliveryOrigin, .accountReceipt)
        XCTAssertEqual(presentation.secondsSinceLastDelivery, 60)
        XCTAssertEqual(noDelivery, ResetAnnouncementEntryView.emptyHeight + 16 + ResetAnnouncementEntriesView.sectionSpacing)
        XCTAssertEqual(withDelivery,
                       ResetAnnouncementEntryView.emptyHeight + 16 + ResetAnnouncementEntriesView.sectionSpacing)
        XCTAssertEqual(ResetAnnouncementEntriesView.height(for: presentation), withDelivery)
        XCTAssertEqual(ResetAnnouncementEntryView.emptyHeadline(
            didResetToday: true, origin: .accountReceipt, language: .chinese),
            "暂无最新重置预告")
        XCTAssertEqual(ResetAnnouncementEntriesView.deliveryAgeHeading(
            origin: .accountReceipt, language: .chinese), "距本账户收到重置券已过 ")
        XCTAssertTrue(ResetAnnouncementEntriesView.deliveryFootnote(
            origin: .accountReceipt, language: .chinese).isEmpty)
        XCTAssertEqual(ResetAnnouncementEntriesView.deliveryProvenanceHelp(
            origin: .accountReceipt, language: .chinese), "按本账户重置券发放时间计时，需自行使用")
        XCTAssertEqual(ResetAnnouncementDisplay.beijingTimestamp(
            ISO8601DateFormatter().date(from: "2026-09-29T18:46:26Z")!),
            "2026-09-30 02:46:26")
    }

    func testPublicDeliveryStillUsesSeparatePublicProvenance() async {
        XCTAssertEqual(ResetAnnouncementEntriesView.deliveryAgeHeading(
            origin: .publicAnnouncement, language: .chinese), "距上次重置已过 ")
        XCTAssertTrue(ResetAnnouncementEntriesView.deliveryFootnote(
            origin: .publicAnnouncement, language: .chinese).isEmpty)
        XCTAssertEqual(ResetAnnouncementEntriesView.deliveryProvenanceHelp(
            origin: .publicAnnouncement, language: .chinese), "按官方发放消息计时，不代表账户到账")
        XCTAssertEqual(ResetAnnouncementEntryView.emptyHeadline(
            didResetToday: true, origin: .publicAnnouncement, language: .chinese),
            "暂无最新重置预告（今天已重置）")
    }

    func testReceiptUpdateDoesNotNavigateOrChangeFilter() async {
        let navigation = ResetAnnouncementsNavigation()
        navigation.filter = .undated
        navigation.selectRecord(id: "unresolved-preview")
        let grant = AccountResetReceipt(grantedAt: Date(timeIntervalSince1970: 1_780_000_000),
                                        title: "Credit granted", description: nil)

        navigation.updateAccountReceipt(grant)

        XCTAssertEqual(navigation.accountReceipt, grant)
        XCTAssertEqual(navigation.filter, .undated)
        XCTAssertEqual(navigation.selectedID, "unresolved-preview")
    }
}
