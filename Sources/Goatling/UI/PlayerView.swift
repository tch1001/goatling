import SwiftUI
import AVFoundation

struct PlayerView: NSViewRepresentable {
    let controller: PlayerController
    func makeNSView(context: Context) -> VideoSurface { let v = VideoSurface(); v.playerLayer.player = controller.player; return v }
    func updateNSView(_ view: VideoSurface, context: Context) { view.playerLayer.player = controller.player }
}
final class VideoSurface: NSView {
    let playerLayer = AVPlayerLayer()
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect); wantsLayer = true; layer = playerLayer; playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
struct TransportView: View {
    @Bindable var controller: PlayerController
    var body: some View {
        VStack {
            Slider(value: Binding(get: { controller.currentTime }, set: { controller.seek($0) }), in: 0...max(0.001, controller.built?.map.outputDuration ?? 0))
            HStack {
                Button { controller.seek(controller.currentTime - 5) } label: { Image(systemName: "gobackward.5") }
                Button { controller.togglePlay() } label: { Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill") }
                Button { controller.seek(controller.currentTime + 5) } label: { Image(systemName: "goforward.5") }
                Text(String(format: "%.1f / %.1f s", controller.currentTime, controller.built?.map.outputDuration ?? 0)).monospacedDigit()
                Spacer()
                Picker("Speed", selection: $controller.playbackRate) {
                    ForEach([Float(1),1.25,1.5,2], id: \.self) { Text(String(format: "%gx", $0)).tag($0) }
                }.frame(width: 100).onChange(of: controller.playbackRate) { _, value in if controller.isPlaying { controller.player.rate = value } }
            }
        }.padding()
    }
}
