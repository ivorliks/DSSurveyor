import SwiftUI

/// 接收機鏡頭即時影像(S599 等,Wi-Fi port 6000)。放樣時用來對準樁位。
struct ReceiverCameraView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var stream: ReceiverCameraStream

    init(host: String) {
        _stream = State(initialValue: ReceiverCameraStream(host: host))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image = stream.image {
                Image(uiImage: image).resizable().scaledToFit()
                    .opacity(stream.state == .streaming ? 1 : 0.4)
            }
            VStack {
                HStack(alignment: .top) {
                    statusLabel
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white.opacity(0.8))
                    }
                    .accessibilityLabel("關閉")
                }
                Spacer()
                if stream.state != .streaming {
                    Text("鏡頭影像同時只能一台裝置觀看;Cube-a 等軟體正在看時,會互相搶走連線。")
                        .font(.footnote).foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .onAppear {
            ScreenAwake.hold("camera", true)
            stream.start()
        }
        .onDisappear {
            ScreenAwake.hold("camera", false)
            stream.stop()
        }
    }

    private var statusLabel: some View {
        Group {
            switch stream.state {
            case .idle, .connecting:
                Label("連線鏡頭中…", systemImage: "antenna.radiowaves.left.and.right")
            case .waiting:
                Label("鏡頭連線中斷,重新連線中…", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .streaming:
                Label(String(format: "%.0f fps", stream.fps), systemImage: "video.fill").foregroundStyle(.green)
            }
        }
        .font(.footnote.monospacedDigit())
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.black.opacity(0.5), in: Capsule())
    }
}
