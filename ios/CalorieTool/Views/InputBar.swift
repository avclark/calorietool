import SwiftUI

/// Pinned to the bottom of a day: a text field, a microphone and a camera.
/// Every input becomes a description, a photo or both.
struct InputBar: View {
    let day: DayKey
    var focused: FocusState<Bool>.Binding

    @Environment(AppStore.self) private var store
    @State private var text = ""
    @State private var photo: Data?
    @State private var spoken = false
    @State private var showCamera = false
    @State private var speech = SpeechRecognizer()

    private var canSend: Bool {
        photo != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let photo, let image = UIImage(data: photo) {
                HStack(alignment: .top, spacing: 8) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Button {
                        self.photo = nil
                    } label: {
                        Label("Remove photo", systemImage: "xmark.circle.fill")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            HStack(alignment: .bottom, spacing: 12) {
                Button {
                    speech.stop()
                    showCamera = true
                } label: {
                    Label("Take photo", systemImage: "camera")
                        .labelStyle(.iconOnly)
                        .font(.title3)
                }

                TextField(photo == nil ? "What was eaten?" : "Add a note (optional)", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .focused(focused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))

                Button {
                    toggleSpeech()
                } label: {
                    Label(
                        speech.isRecording ? "Stop listening" : "Speak",
                        systemImage: speech.isRecording ? "stop.circle.fill" : "mic"
                    )
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .foregroundStyle(speech.isRecording ? Color.red : Color.accentColor)
                }

                if canSend {
                    Button {
                        send()
                    } label: {
                        Label("Log", systemImage: "arrow.up.circle.fill")
                            .labelStyle(.iconOnly)
                            .font(.title)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { photo = $0 }
                .ignoresSafeArea()
        }
        .alert(
            "Voice input",
            isPresented: Binding(get: { speech.problem != nil }, set: { if !$0 { speech.problem = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(speech.problem ?? "")
        }
        .onDisappear { speech.stop() }
    }

    /// The transcript lands in the text field, after anything already typed,
    /// so it can be corrected before sending.
    private func toggleSpeech() {
        let existing = text.trimmingCharacters(in: .whitespacesAndNewlines)
        speech.toggle { transcript in
            spoken = true
            text = existing.isEmpty ? transcript : existing + " " + transcript
        }
    }

    private func send() {
        speech.stop()
        let sentText = text
        let sentPhoto = photo
        let wasSpoken = spoken
        text = ""
        photo = nil
        spoken = false
        Task {
            let saved = await store.addEntry(text: sentText, photo: sentPhoto, spoken: wasSpoken, on: day)
            if !saved, text.isEmpty, photo == nil {
                // Put the input back so nothing typed is lost.
                text = sentText
                photo = sentPhoto
                spoken = wasSpoken
            }
        }
    }
}
