import SwiftUI

struct ContentView: View {
    let isReviewMode = ProcessInfo.processInfo.environment["REVIEW"] != nil
    var body: some View {
        if isReviewMode {
            Text("Reviewer")
        } else {
            Text("Notes")
        }
    }
}
