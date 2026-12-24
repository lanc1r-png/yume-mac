import Foundation

@main struct DesktopPlaybackPolicyTests {
    static func main() {
        precondition(DesktopPlaybackPolicy.quality(["2160p", "480p", "1080p", "720p"], preferred: nil) == 2)
        precondition(DesktopPlaybackPolicy.quality(["2160p", "720p"], preferred: "2160p") == 0)
        precondition(DesktopPlaybackPolicy.quality(["2160p", "1440p"], preferred: nil) == 1)
        precondition(DesktopPlaybackPolicy.quality([], preferred: nil) == nil)
        precondition(DesktopPlaybackPolicy.position(.nan, duration: 100) == nil)
        precondition(DesktopPlaybackPolicy.position(105, duration: 100) == 100)
        precondition(DesktopPlaybackPolicy.resume(45, duration: 100) == 45)
        precondition(DesktopPlaybackPolicy.resume(95, duration: 100) == 0)
        precondition(DesktopPlaybackPolicy.webProgress(20, duration: 1400))
        precondition(!DesktopPlaybackPolicy.webProgress(20, duration: 30))
        precondition(!DesktopPlaybackPolicy.webProgress(.infinity, duration: 1400))
        precondition(!DesktopPlaybackPolicy.hideControls(elapsed: 2.99, canHide: true, interacting: false))
        precondition(DesktopPlaybackPolicy.hideControls(elapsed: 3, canHide: true, interacting: false))
        precondition(!DesktopPlaybackPolicy.hideControls(elapsed: 10, canHide: true, interacting: true))
        precondition(!DesktopPlaybackPolicy.hideControls(elapsed: 10, canHide: false, interacting: false))
        precondition(!DesktopPlaybackPolicy.hideControls(elapsed: .nan, canHide: true, interacting: false))
        precondition(DesktopPlaybackPolicy.timelineDuration(.infinity) == nil)
        precondition(DesktopPlaybackPolicy.timelineDuration(0) == nil)
        precondition(DesktopPlaybackPolicy.timelineDuration(240) == 240)
        precondition(DesktopPlaybackPolicy.timeLabel(65) == "01:05")
        precondition(DesktopPlaybackPolicy.timeLabel(3661) == "1:01:01")
        precondition(DesktopPlaybackPolicy.timeLabel(.nan) == "--:--")
        print("Desktop playback tests passed")
    }
}
