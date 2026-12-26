import AVFoundation
import SwiftUI

@main
struct DouyinRemoteTV: App {
  @StateObject private var feed = Store()

  var body: some Scene {
    WindowGroup {
      ContentView()
        .preferredColorScheme(.dark)
        .environmentObject(feed)
        .task {
          let session = AVAudioSession.sharedInstance()
          try? session.setCategory(.playback, mode: .moviePlayback)
        }
    }
  }
}
