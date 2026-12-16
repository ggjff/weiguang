import PhotosUI
import SwiftUI
import UIKit

struct ComposeView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var sending = false
    @State private var progress = ""
    @FocusState private var focused: Bool

    private var canSend: Bool {
        !sending
            && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !images.isEmpty)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $text)
                    .focused($focused)
                    .frame(minHeight: 140)
                    .padding(8)
                    .background(Theme.retweetBackground,
                                in: RoundedRectangle(cornerRadius: 12))
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("分享新鲜事…")
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 16)
                                .allowsHitTesting(false)
                        }
                    }

                if !images.isEmpty {
                    LazyVGrid(columns: Array(
                        repeating: GridItem(.flexible(), spacing: 6), count: 3),
                              spacing: 6) {
                        ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                            ZStack(alignment: .topTrailing) {
                                Color.clear
                                    .aspectRatio(1, contentMode: .fit)
                                    .frame(maxWidth: .infinity)
                                    .overlay {
                                        Image(uiImage: image)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(maxWidth: .infinity,
                                                   maxHeight: .infinity)
                                            .clipped()
                                    }
                                    .clipped()
                                    .clipShape(RoundedRectangle(
                                        cornerRadius: 8))
                                Button {
                                    images.remove(at: index)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.white, .black.opacity(0.45))
                                }
                                .padding(4)
                            }
                        }
                    }
                }

                HStack {
                    PhotosPicker(selection: $pickerItems,
                                 maxSelectionCount: 9,
                                 matching: .images) {
                        Label("图片 \(images.count)/9", systemImage: "photo.on.rectangle")
                            .font(.subheadline)
                            .foregroundStyle(Theme.accent)
                    }
                    Spacer()
                    if !progress.isEmpty {
                        Text(progress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("\(text.count) 字")
                        .font(.caption)
                        .foregroundStyle(text.count > 2000 ? .red : .secondary)
                }
                Spacer()
            }
            .padding()
            .navigationTitle("发微博")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "发送中…" : "发送") {
                        Task { await send() }
                    }
                    .fontWeight(.semibold)
                    .disabled(!canSend)
                }
            }
            .onChange(of: pickerItems) {
                Task { await loadImages() }
            }
            .task { focused = true }
        }
    }

    private func loadImages() async {
        var loaded: [UIImage] = []
        for item in pickerItems.prefix(9) {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                loaded.append(image)
            }
        }
        images = loaded
    }

    private func send() async {
        sending = true
        defer {
            sending = false
            progress = ""
        }
        do {
            var picIDs: [String] = []
            for (index, image) in images.enumerated() {
                progress = "上传图片 \(index + 1)/\(images.count)"
                guard let data = image.jpegData(compressionQuality: 0.85) else {
                    continue
                }
                let picID = try await session.api.uploadPic(
                    data: data,
                    filename: "weiguang-\(index).jpg",
                    mime: "image/jpeg")
                picIDs.append(picID)
            }
            progress = "发布中…"
            let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
            try await session.api.publish(
                text: body.isEmpty ? "分享图片" : body,
                picIDs: picIDs)
            session.showToast("发布成功")
            dismiss()
        } catch {
            session.handle(error)
        }
    }
}
