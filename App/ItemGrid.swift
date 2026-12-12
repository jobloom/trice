import SwiftUI
import TriceCore
#if os(macOS)
import AppKit
#endif

// The grid (#9, P2-11): the list on screen as large pictures, an alternative to its rows, chosen
// for each list as its order is. On the Mac a click selects, ⌘-click and ⇧-click select several,
// the arrows move the selection, and a double-click or Return plays; on iPhone and iPad a tap plays,
// and Select picks several. The item's menu, dragging onto a folder or playlist and the keys are the
// rows' own.

/// How a list is shown: rows, or a grid of large pictures.
enum ListLayout: String, CaseIterable {
    case list, grid
}

extension LibraryModel {
    /// The layout chosen for `scope`, kept for each list as its order is; rows until another is
    /// chosen.
    func layout(for scope: LibraryScope) -> ListLayout {
        preferences.string(forKey: Self.layoutKey(scope)).flatMap(ListLayout.init(rawValue:)) ?? .list
    }

    func setLayout(_ layout: ListLayout, for scope: LibraryScope) {
        objectWillChange.send()
        preferences.set(layout.rawValue, forKey: Self.layoutKey(scope))
    }

    static func layoutKey(_ scope: LibraryScope) -> String { "listLayout." + scope.key }
}

/// as List or as Grid, for the list on screen, as Notes and Finder offer them.
struct LayoutPicker: View {
    @Binding var layout: ListLayout

    var body: some View {
        Picker("View", selection: $layout) {
            #if os(macOS)
            Label("as List", systemImage: "list.bullet").tag(ListLayout.list)
            Label("as Grid", systemImage: "square.grid.2x2").tag(ListLayout.grid)
            #else
            Label("List", systemImage: "list.bullet").tag(ListLayout.list)
            Label("Grid", systemImage: "square.grid.2x2").tag(ListLayout.grid)
            #endif
        }
        #if os(macOS)
        .pickerStyle(.segmented)
        .help("Show this list as rows or as a grid of large pictures (⌘1, ⌘2)")
        #endif
        .accessibilityIdentifier("layout-picker")
    }
}

/// The grid of a list: a cell for each item, with its picture, title, length and progress.
struct ItemGrid<Menu: View>: View {
    let items: [Video]
    @Binding var selection: Set<UUID>
    let thumbnails: ThumbnailCache?
    let missing: Set<UUID>
    let nowPlaying: UUID?
    let isWatched: (Video) -> Bool
    let folderName: (Video) -> String?
    /// Plays the first of the items, in the grid's order.
    let play: (Set<UUID>) -> Void
    /// An item to scroll to, as Go to Current Item asks; set back to nil once shown.
    @Binding var reveal: UUID?
    /// The item's menu, for the items it acts on: the selection when the item is in it, else the item.
    @ViewBuilder let menu: (Set<UUID>) -> Menu
    #if os(macOS)
    /// The items a drag of `id` carries, as one URL.
    var dragged: (UUID) -> URL = { ItemDrag.url(for: [$0]) }
    /// ⌫: asks to remove the selected items, or takes them out of the playlist on screen.
    var delete: (() -> Void)?
    /// Told whether the grid has the keyboard's focus, which then gets the arrows.
    var focusChanged: (Bool) -> Void = { _ in }
    /// Goes up each time Edit > Select All (⌘A) asks the grid with the focus to select every item.
    var selectAllRequests = 0
    #else
    /// Select is on: a tap picks the item instead of playing it.
    var isSelecting = false
    #endif

    @ViewState private var gridSelection = GridSelection()
    @ViewState private var columns = 1
    #if os(macOS)
    @FocusState private var isFocused: Bool
    private let minimumWidth: CGFloat = 190
    private let spacing: CGFloat = 18
    #else
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var minimumWidth: CGFloat { sizeClass == .compact ? 150 : 200 }
    private let spacing: CGFloat = 14
    #endif
    private let padding: CGFloat = 16

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing, alignment: .top),
                                             count: columnCount(for: geometry.size.width)),
                              alignment: .leading, spacing: spacing) {
                        ForEach(items) { video in cell(video) }
                    }
                    .padding(padding)
                }
                .background(Self.background)
                .onChange(of: reveal) { _, id in
                    guard let id else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                    reveal = nil
                }
                .onChange(of: gridSelection.focus) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                }
            }
            .onAppear { columns = columnCount(for: geometry.size.width) }
            .onChange(of: geometry.size.width) { _, width in columns = columnCount(for: width) }
        }
        .onChange(of: selection) { _, chosen in gridSelection.adopt(chosen) }
        .onAppear { gridSelection.adopt(selection) }
        #if os(macOS)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onChange(of: isFocused) { _, focused in focusChanged(focused) }
        .onDisappear { focusChanged(false) }
        .onMoveCommand { direction in move(direction) }
        .onDeleteCommand { delete?() }
        .onChange(of: selectAllRequests) { _, _ in
            gridSelection.selectAll(items.map(\.id))
            selection = gridSelection.selected
        }
        #endif
        .accessibilityIdentifier("item-grid")
    }

    /// The lists' own background, under the cells as under the rows.
    private static var background: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    private func columnCount(for width: CGFloat) -> Int {
        max(1, Int((width - 2 * padding + spacing) / (minimumWidth + spacing)))
    }

    private func cell(_ video: Video) -> some View {
        let isSelected = selection.contains(video.id)
        return ItemCard(video: video, thumbnails: thumbnails, isMissing: missing.contains(video.id),
                        isPlaying: nowPlaying == video.id, isWatched: isWatched(video), folderName: folderName(video),
                        isSelected: isSelected, showsCheckmark: showsCheckmarks)
            .id(video.id)
            .contentShape(Rectangle())
            #if os(macOS)
            .onTapGesture { click(video.id) }
            // At once, beside the click that selects, so a click never waits to tell itself from a
            // double-click.
            .simultaneousGesture(TapGesture(count: 2).onEnded { play([video.id]) })
            .onDrag { NSItemProvider(object: dragged(video.id) as NSURL) }
            #else
            .onTapGesture { tap(video.id) }
            #endif
            .contextMenu { menu(isSelected ? selection : [video.id]) }
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { play([video.id]) }
            .accessibilityIdentifier("item-" + video.title)
    }

    private var showsCheckmarks: Bool {
        #if os(macOS)
        false
        #else
        isSelecting
        #endif
    }

    #if os(macOS)
    /// A click selects, ⌘-click adds or takes away, ⇧-click selects from the last item clicked, as
    /// in the lists; the grid takes the keyboard's focus for the arrows, Return and ⌫.
    private func click(_ id: UUID) {
        let flags = Self.modifiers
        gridSelection.adopt(selection)
        gridSelection.click(id, toggling: flags.contains(.command), extending: flags.contains(.shift), in: items.map(\.id))
        selection = gridSelection.selected
        isFocused = true
    }

    private func move(_ direction: MoveCommandDirection) {
        let way: GridSelection.Direction
        switch direction {
        case .up: way = .up
        case .down: way = .down
        case .left: way = .left
        case .right: way = .right
        @unknown default: return
        }
        gridSelection.adopt(selection)
        gridSelection.move(way, columns: columns, extending: Self.modifiers.contains(.shift), in: items.map(\.id))
        selection = gridSelection.selected
    }

    /// The keys held with the click or the arrow being handled: those held now, and those its event
    /// carries, as a key the app routes to the grid does.
    private static var modifiers: NSEvent.ModifierFlags {
        let event = NSApp.currentEvent.flatMap { [.leftMouseDown, .leftMouseUp, .keyDown].contains($0.type) ? $0 : nil }
        return NSEvent.modifierFlags.union(event?.modifierFlags ?? []).intersection(.deviceIndependentFlagsMask)
    }
    #else
    /// A tap plays, as a row's does; with Select on it picks the item or lets it go.
    private func tap(_ id: UUID) {
        guard isSelecting else { return play([id]) }
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }
    #endif
}

/// A grid cell: the item's picture, large, with its title, artist or folder, length and progress.
struct ItemCard: View {
    let video: Video
    let thumbnails: ThumbnailCache?
    let isMissing: Bool
    let isPlaying: Bool
    let isWatched: Bool
    let folderName: String?
    let isSelected: Bool
    /// Select is on, on iPhone and iPad: a check mark says whether the item is picked.
    var showsCheckmark = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if isMissing {
                        RoundedRectangle(cornerRadius: 10).fill(.indigo.opacity(0.12))
                            .overlay { Image(systemName: "exclamationmark.icloud").font(.title).foregroundStyle(.orange) }
                    } else {
                        ItemThumbnail(video: video, thumbnails: thumbnails, maxPixels: ItemThumbnail.largePixels,
                                      placeholder: video.isAudio ? "music.note" : "film", symbolFont: .largeTitle)
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    if video.position > 0, !isMissing {
                        ProgressView(value: video.progress)
                            .progressViewStyle(.linear)
                            .tint(.white)
                            .padding(.horizontal, 8).padding(.bottom, 6)
                            .accessibilityHidden(true)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), lineWidth: 3)
                }
                if showsCheckmark {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title2).symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.black.opacity(0.35)))
                        .padding(6)
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(video.title).font(.callout.weight(.medium)).lineLimit(2)
                if isWatched {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.secondary).imageScale(.small)
                }
                if isPlaying {
                    Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint).imageScale(.small)
                }
            }
            Text(isMissing ? "Not on \(ThisDevice.name)"
                 : ([video.channel ?? folderName, TimeSlider.time(video.duration)] as [String?]).compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(isMissing ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).lineLimit(1)
        }
        .padding(4)
        .background(isSelected ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 12))
        // One element, read as its row is.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(VideoRow.spokenDescription(of: video, isPlaying: isPlaying, isWatched: isWatched,
                                                       isMissing: isMissing, folderName: folderName))
    }
}
