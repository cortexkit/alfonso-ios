import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Alfonso

@MainActor
enum CommandPaletteRenderTestsHelpers {
    static let transcript = #"""
    {"acceptedModalities":["image","pdf","text"],"acceptsAttachments":true,"activity":"idle","activityAtMs":1793431700000,
     "historyVersion":2,"lastRun":{"runId":"run_1","state":"completed"},"nextBeforeOrdinal":1,
     "version":"history:2:lineage:lin_render","messages":[
     {"blockSummaries":[],"createdAtMs":1793431600000,"messageId":"msg_render_1","network":"unknown","ordinal":11,"role":"user",
      "text":"Can you finish the review notes before lunch?",
      "parts":[{"partIndex":0,"partKey":"prt_1","text":"Can you finish the review notes before lunch?","type":"text"}]},
     {"blockSummaries":[],"createdAtMs":1793431610000,"completedAtMs":1793431650000,"messageId":"msg_render_2","network":"unknown","ordinal":12,"role":"assistant",
      "text":"Done. The notes are in the review, grouped by file, with the two blocking ones first.",
      "parts":[{"partIndex":0,"partKey":"prt_2","text":"Done. The notes are in the review, grouped by file, with the two blocking ones first.","type":"text"}]},
     {"blockSummaries":[],"createdAtMs":1793431660000,"messageId":"msg_render_3","network":"unknown","ordinal":13,"role":"user",
      "text":"Thanks. Next, the migration plan for the settings screen.",
      "parts":[{"partIndex":0,"partKey":"prt_3","text":"Thanks. Next, the migration plan for the settings screen.","type":"text"}]},
     {"blockSummaries":[],"createdAtMs":1793431670000,"completedAtMs":1793431700000,"messageId":"msg_render_4","network":"unknown","ordinal":14,"role":"assistant",
      "text":"I'll start with the screens that read settings directly, then move the stored values in one step so nothing reads a half-moved setting.",
      "parts":[{"partIndex":0,"partKey":"prt_4","text":"I'll start with the screens that read settings directly, then move the stored values in one step so nothing reads a half-moved setting.","type":"text"}]}
    ]}
    """#
}
