import AppKit
import HogCore
import SwiftUI

// What the pages besides the main one are built from (the main page: `MenuParts`, `MenuRows`).

/// An explanation text: one point is a paragraph, several (one per line in the data) a bulleted list.
struct Points: View {
    let text: String

    var body: some View {
        let points = Format.points(text)
        if points.count <= 1 {
            Text(points.first ?? "").fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(Theme.quietText)
                        Text(p).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// A titled part of an explanation ("Là gì", "Tắt thì sao"…).
struct Part<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            content
        }
    }
}

/// "đừng tắt" / "đang dùng" / "có thể tắt" / "tắt vô ích" next to a running thing.
struct SafetyTag: View {
    @EnvironmentObject var model: HogModel
    let s: Overview.Safety

    var body: some View {
        Text(Format.safety(s, model.lang)).font(.caption).lineLimit(1).fixedSize().foregroundStyle(color)
    }

    var color: Color {
        switch s { case .keep: .red; case .inUse: .blue; case .canStop: .green; case .restarts: .secondary }
    }
}

/// The head of every page but the main one: the way back, and what the page is.
struct PageHead: View {
    @EnvironmentObject var model: HogModel
    let title: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Button { model.page = model.back } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left").font(.caption.weight(.semibold))
                    Text(model.t("Quay lại", "Back")).fontWeight(.medium)
                }
                .foregroundStyle(Theme.accentInk).contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            Spacer(minLength: 8)
            Text(title).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1)
        }
        .padding(.horizontal, 14).padding(.top, Theme.s3).padding(.bottom, Theme.s2)
    }
}
