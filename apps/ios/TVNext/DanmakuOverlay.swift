import SwiftUI
import AVFoundation
import UIKit

struct DanmakuOverlay: View {
    let player: AVPlayer
    let comments: [DanmakuComment]
    let options: DanmakuOptions
    @State private var positioned: [NativeScheduledDanmaku] = []

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !options.enabled || positioned.isEmpty)) { _ in
                Canvas { context, size in
                    let now = player.currentTime().seconds - options.offset
                    if options.enabled && options.visibleModeMask != 0 && now.isFinite {
                        context.opacity = options.opacity
                        var low = 0, high = positioned.count
                        while low < high {
                            let middle = (low + high) / 2
                            if positioned[middle].comment.time <= now { low = middle + 1 } else { high = middle }
                        }
                        var index = low - 1
                        let longestDuration = max(options.duration, options.effectiveFixedDuration)
                        while index >= 0 && positioned[index].comment.time > now - longestDuration {
                            let item = positioned[index], c = item.comment
                            index -= 1
                            guard now < item.end else { continue }
                            let progress = (now - c.time) / (item.end - c.time)
                            let x = c.mode == 4 || c.mode == 5 ? (size.width - item.width) / 2 :
                                c.mode == 6 ? -item.width + progress * (size.width + item.width) : size.width - progress * (size.width + item.width)
                            let y = c.mode == 4 ? size.height - Double(item.lane + 1) * (options.fontSize + 8) : Double(item.lane) * (options.fontSize + 8)
                            let color = Color(red: Double((c.color >> 16) & 255) / 255, green: Double((c.color >> 8) & 255) / 255, blue: Double(c.color & 255) / 255)
                            let text = Text(c.text).font(.system(size: options.fontSize)).foregroundColor(color)
                            var layer = context
                            layer.addFilter(.shadow(color: c.color == 0 ? .white : .black, radius: 1))
                            layer.draw(text, at: CGPoint(x: x, y: y), anchor: .topLeading)
                        }
                    }
                }
            }
            .onAppear { layout(geometry.size) }
            .onChange(of: geometry.size) { _, size in layout(size) }
            .onChange(of: comments) { _, _ in layout(geometry.size) }
            .onChange(of: options) { _, _ in layout(geometry.size) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private func layout(_ size: CGSize) {
        let count = max(1, Int(size.height * options.area / (options.fontSize + 8)))
        let font = UIFont.systemFont(ofSize: options.fontSize)
        positioned = options.scheduleDanmaku(comments, width: size.width, lanes: count) { text in
            (text as NSString).size(withAttributes: [.font: font]).width
        }
    }
}
