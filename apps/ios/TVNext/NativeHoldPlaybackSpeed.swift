import SwiftUI

struct NativeHoldPlaybackSpeed: View {
    @ObservedObject var library: MediaLibraryStore
    @GestureState private var held = false

    var body: some View {
        if library.current != nil || library.localFileName != nil {
            Label(library.isPlaybackSpeedHeld ? "正在 2× 播放" : "按住 2× 播放",
                  systemImage: "forward.fill")
                .font(.subheadline)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(.thinMaterial, in: Capsule())
                .contentShape(Rectangle())
                .gesture(
                    LongPressGesture(minimumDuration: 0.2, maximumDistance: 22)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .updating($held) { value, state, _ in
                            if case .second(true, _) = value { state = true }
                        }
                )
                .onChange(of: held) { _, pressing in
                    if pressing { library.beginPlaybackSpeedHold() }
                    else { library.endPlaybackSpeedHold() }
                }
                .onDisappear { library.endPlaybackSpeedHold() }
                .accessibilityLabel("按住 2× 播放")
                .accessibilityHint("也可用播放速度菜单选择固定倍速")
                .accessibilityIdentifier("hold-playback-speed")
        }
    }
}
