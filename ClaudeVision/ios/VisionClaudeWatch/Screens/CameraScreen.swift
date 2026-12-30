import SwiftUI
import UIKit

struct CameraScreen: View {
    @ObservedObject var model: WatchModel
    private var taking: Bool { model.busy == "Taking a picture" }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let picture = model.picture, let image = UIImage(data: picture.preview) {
                    Image(uiImage: image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 10))
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                    Button { Task { await model.sendPictureToDocket() } } label: { Label("Send to Docket", systemImage: "tray.and.arrow.down.fill").frame(maxWidth: .infinity) }
                        .buttonStyle(.borderedProminent)
                    Speak(title: "Ask about it", icon: "mic.fill", prompt: "What about it?") { text in Task { await model.askAboutPicture(text) } }
                    Button { Task { await model.askAboutPicture("Solve this and explain the steps briefly.") } } label: { Label("Solve this", systemImage: "x.squareroot").frame(maxWidth: .infinity) }
                    Button { Task { await model.askAboutPicture("Explain this with a moving drawing.") } } label: { Label("Animate it", systemImage: "scribble.variable").frame(maxWidth: .infinity) }
                    Button { Task { await model.takePicture() } } label: { Label("Retake", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity) }
                    Button(role: .destructive) { withAnimation { model.dropPicture() } } label: { Label("Discard", systemImage: "trash").frame(maxWidth: .infinity) }
                } else {
                    Button { Task { await model.takePicture() } } label: { shutter }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Take a picture")
                    Text("Your glasses take it. Then send it to Docket, ask about it, or have Claude solve it. Your iPhone has to be nearby.")
                        .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            .disabled(model.busy != nil)
            .padding(.horizontal, 4)
        }
    }

    private var shutter: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.9), lineWidth: 5)
            Circle().fill(.white).padding(9).scaleEffect(taking ? 0.75 : 1)
            Image(systemName: "camera.fill").font(.title2).foregroundStyle(.black)
        }
        .frame(width: 96, height: 96)
        .animation(taking ? .easeInOut(duration: 0.5).repeatForever() : .spring, value: taking)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}
