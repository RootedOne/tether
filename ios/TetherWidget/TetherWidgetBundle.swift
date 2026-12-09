import SwiftUI
import WidgetKit

@main
struct TetherWidgetBundle: WidgetBundle {
    var body: some Widget {
        if #available(iOS 16.1, *) {
            TetherLiveActivityWidget()
        }
    }
}
