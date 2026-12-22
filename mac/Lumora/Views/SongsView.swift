// The Songs panel: name the open song, open or delete a kept one, or start a new one.
import LumoraStudio
import SwiftUI

struct SongsView: View {
    @Bindable var songs: SongsPanel
    @FocusState private var isNaming: Bool
    @State private var deleting: SongsPanel.Row?
    @Environment(\.stage) private var stage

    var body: some View {
        ZStack {
            Color(red: 10 / 255, green: 0, blue: 18 / 255).opacity(0.55)
                .onTapGesture { songs.close() }
                .accessibilityHidden(true)
            panel
                .frame(width: min(560, stage.vw(90)))
                .accessibilityElement(children: .contain)
                .accessibilityAddTraits(.isModal)
        }
        .onAppear { isNaming = true }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, presenting: deleting) { row in
            Button("Delete", role: .destructive) { songs.delete(row) }
        } message: { _ in Text("This can't be undone.") }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Songs").font(.system(size: 24, weight: .bold)).padding(.bottom, 14)
            HStack(spacing: 8) {
                TextField("Song name", text: $songs.name, prompt: Text("Name this song").foregroundStyle(Theme.dim))
                    .focused($isNaming)
                    .modifier(EntryBox(isFocused: isNaming))
                    .onChange(of: songs.name) { if songs.name.count > 60 { songs.name = String(songs.name.prefix(60)) } }
                    .onSubmit { songs.save() }
                Button("Save") { songs.save() }
            }
            Text(songs.note).font(.system(size: 13)).foregroundStyle(Theme.number).frame(minHeight: 17).padding(.vertical, 8)
            list
            HStack {
                Button("Start a new song") { songs.startNew() }.buttonStyle(LinkButtonStyle())
                Spacer()
                Button("Close") { songs.close() }
            }
            .padding(.top, 16)
            Text("Every song is saved as you go, on this Mac only. Unnamed songs are kept as drafts (the newest 20).")
                .font(.system(size: 13)).foregroundStyle(Theme.dim).padding(.top, 16)
        }
        .font(.system(size: 14))
        .buttonStyle(PanelButtonStyle())
        .modifier(Card(opacity: 0.85))
    }

    @ViewBuilder private var list: some View {
        if songs.rows.isEmpty {
            Text("No songs yet. Make some music: it's kept as a draft until you name it.")
                .font(.system(size: 13)).foregroundStyle(Theme.dim).padding(.vertical, 10)
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(songs.rows) { row in
                        Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
                        rowView(row).padding(.vertical, 10)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: stage.vh(46))
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func rowView(_ row: SongsPanel.Row) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(row.name).fontWeight(.semibold)
                    if row.isDraft { Tag(text: "Draft") }
                }
                Text(row.detail).font(.system(size: 13)).foregroundStyle(Theme.dim)
            }
            Spacer(minLength: 0)
            if row.isOpen {
                Tag(text: "Open", color: Theme.number)
            } else {
                Button("Open") { songs.open(row) }.accessibilityLabel("Open \(row.name)")
                Button("Delete") { deleting = row }.buttonStyle(PanelButtonStyle(isDanger: true)).accessibilityLabel("Delete \(row.name)")
            }
        }
        .lineLimit(1)
    }

    private struct Tag: View {
        let text: String
        var color = Theme.dim

        var body: some View {
            Text(text.uppercased())
                .font(.system(size: 11, design: .monospaced)).kerning(0.7)
                .foregroundStyle(color)
                .padding(.horizontal, 7).padding(.vertical, 1)
                .overlay { Capsule().strokeBorder(color.opacity(0.6)) }
        }
    }
}

private struct PanelButtonStyle: ButtonStyle {
    var isDanger = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let highlight: Color = isDanger ? Theme.recording : .white.opacity(0.7)
        configuration.label
            .foregroundStyle(isDanger && hovering ? Theme.blocked : Theme.ink)
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(.white.opacity(configuration.isPressed ? 0.2 : 0.08), in: .capsule)
            .overlay { Capsule().strokeBorder(hovering ? highlight : .white.opacity(0.25)) }
            .contentShape(.capsule)
            .onHover { hovering = $0 }
    }
}
