import AppKit
import InterjectCore
import SwiftUI

/// Dedicated native macOS window for reviewing, adding, and fixing misspelled words and phrases.
@MainActor final class WordsWindowController {
    private var window: NSWindow?
    private let dictation: Dictation
    private let prefs: Preferences

    init(dictation: Dictation, prefs: Preferences) {
        self.dictation = dictation
        self.prefs = prefs
    }

    func show() {
        if window == nil {
            let root = WordsManagerView(dictation: dictation, prefs: prefs)
            let host = NSHostingController(rootView: root)
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 490, height: 540),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "Learned Words"
            w.minSize = NSSize(width: 430, height: 420)
            w.contentViewController = host
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = false
            if !w.setFrameUsingName("WordsWindow") { w.center() }
            w.setFrameAutosaveName("WordsWindow")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct WordsManagerView: View {
    @ObservedObject var dictation: Dictation
    @ObservedObject var prefs: Preferences

    @State private var heardInput = ""
    @State private var keptInput = ""
    @State private var search = ""
    @State private var selectedRange: ClosedRange<Int>?
    @State private var addingAliasFor: String?
    @State private var aliasInput = ""
    @FocusState private var focusedField: Field?

    private enum Field: Hashable { case heard, kept, alias }

    private struct WordGroup: Identifiable {
        let replacement: String
        let mishearings: [String]
        var id: String { replacement }
    }

    private var groups: [WordGroup] {
        var bucket: [String: [String]] = [:]
        for (heard, kept) in prefs.corrections.entries {
            bucket[kept, default: []].append(heard)
        }
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return bucket.map { WordGroup(replacement: $0.key, mishearings: $0.value.sorted()) }
            .filter { g in
                q.isEmpty
                    || g.replacement.lowercased().contains(q)
                    || g.mishearings.contains(where: { $0.contains(q) })
            }
            .sorted { $0.replacement.localizedCaseInsensitiveCompare($1.replacement) == .orderedAscending }
    }

    private var lastTokens: [String] {
        dictation.last.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                headerSection
                addBar
                if !dictation.recentlyLearned.isEmpty {
                    recentlyLearnedBanner
                }
                if !lastTokens.isEmpty {
                    lastDictationFixCard
                }
            }
            .padding(16)

            Divider()

            dictionaryListSection
        }
        .frame(minWidth: 430, minHeight: 420)
    }

    // MARK: - Header & Add Bar

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 30, height: 30)
                Image(systemName: "text.badge.checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Learned Words & Spelling")
                    .font(.system(size: 14, weight: .semibold))
                Text("Interject auto-learns names when you backspace and retype them, or you can teach exact fixes below.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private var addBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("WHEN HEARD")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("e.g. virut or anti gravity", text: $heardInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .focused($focusedField, equals: .heard)
                    .onSubmit { focusedField = .kept }
            }

            Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 14)

            VStack(alignment: .leading, spacing: 3) {
                Text("REPLACE WITH")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                TextField("e.g. Virat", text: $keptInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .focused($focusedField, equals: .kept)
                    .onSubmit(addReplacement)
            }

            Button(action: addReplacement) {
                Text("Add")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(canAdd ? Color.accentColor : Color.secondary.opacity(0.35))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canAdd)
            .padding(.top, 14)
        }
        .padding(11)
        .background(cardBackground)
    }

    private var canAdd: Bool {
        !Corrections.normalizeKey(heardInput).isEmpty &&
        !keptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func addReplacement() {
        let key = Corrections.normalizeKey(heardInput)
        let kept = keptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !kept.isEmpty else { return }
        prefs.corrections.set(key, to: kept)
        dictation.refreshCorrections()
        heardInput = ""
        keptInput = ""
        selectedRange = nil
        focusedField = .heard
    }

    // MARK: - Recently Auto-Learned

    private var recentlyLearnedBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.green)
                Text("Auto-learned from your recent edit")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
            }
            ForEach(dictation.recentlyLearned) { item in
                HStack(spacing: 6) {
                    Text(item.heard)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.tertiary)
                    Text(item.kept)
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    Button("Undo") { dictation.undoLearned(item) }
                        .font(.system(size: 11, weight: .medium))
                        .buttonStyle(.plain)
                        .foregroundStyle(.orange)
                    Button {
                        dictation.dismissLearned(item)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.green.opacity(0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Color.green.opacity(0.24), lineWidth: 0.75)
        )
    }

    // MARK: - Quick Fix from Last Dictation

    private var lastDictationFixCard: some View {
        let tokens = lastTokens
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Fix from Last Dictation", systemImage: "wand.and.stars")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(selectedRange == nil ? "Click a word (or adjacent words)" : "Type replacement above")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }

            let shown = tokens.count > 36 ? Array(tokens.suffix(36)) : tokens
            FlowLayout(spacing: 5) {
                ForEach(shown.indices, id: \.self) { idx in
                    let word = shown[idx]
                    let clean = Corrections.parts(word).1
                    let isSelected = selectedRange?.contains(idx) == true
                    Button {
                        selectToken(at: idx, in: shown)
                    } label: {
                        Text(word)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .white : .primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(clean.isEmpty)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(cardBackground)
    }

    private func selectToken(at idx: Int, in tokens: [String]) {
        if let r = selectedRange {
            if r.contains(idx) {
                selectedRange = nil
                heardInput = ""
                return
            } else if idx == r.upperBound + 1, r.count < 3 {
                selectedRange = r.lowerBound...idx
            } else if idx == r.lowerBound - 1, r.count < 3 {
                selectedRange = idx...r.upperBound
            } else {
                selectedRange = idx...idx
            }
        } else {
            selectedRange = idx...idx
        }
        if let r = selectedRange {
            let phrase = tokens[r].map { Corrections.parts($0).1 }.filter { !$0.isEmpty }.joined(separator: " ")
            heardInput = phrase.lowercased()
            focusedField = .kept
        }
    }

    // MARK: - Grouped Dictionary List

    private var dictionaryListSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Filter words or mishearings…", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.05)))

                Text("\(prefs.corrections.entries.count) rule\(prefs.corrections.entries.count == 1 ? "" : "s")")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            if groups.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(groups) { group in
                            groupCard(group)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
            }
        }
    }

    private func groupCard(_ group: WordGroup) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(group.replacement)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    if addingAliasFor == group.replacement {
                        addingAliasFor = nil; aliasInput = ""
                    } else {
                        addingAliasFor = group.replacement; aliasInput = ""
                        DispatchQueue.main.async { focusedField = .alias }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Mishearing")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.accentColor.opacity(0.11)))
                }
                .buttonStyle(.plain)

                Button {
                    for m in group.mishearings { prefs.corrections.entries[m] = nil }
                    dictation.refreshCorrections()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Remove all rules for \(group.replacement)")
            }

            FlowLayout(spacing: 5) {
                ForEach(group.mishearings, id: \.self) { heard in
                    HStack(spacing: 4) {
                        Text(heard)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Button {
                            prefs.corrections.entries[heard] = nil
                            dictation.refreshCorrections()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Forget “\(heard)”")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(Color.primary.opacity(0.06)))
                }
            }

            if addingAliasFor == group.replacement {
                HStack(spacing: 6) {
                    TextField("Another mishearing for \(group.replacement)…", text: $aliasInput)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .font(.system(size: 11.5))
                        .focused($focusedField, equals: .alias)
                        .onSubmit { commitAlias(for: group.replacement) }
                    Button("Save") { commitAlias(for: group.replacement) }
                        .font(.system(size: 11, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                        .disabled(Corrections.normalizeKey(aliasInput).isEmpty)
                    Button("Cancel") { addingAliasFor = nil; aliasInput = "" }
                        .font(.system(size: 11))
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
    }

    private func commitAlias(for replacement: String) {
        let key = Corrections.normalizeKey(aliasInput)
        guard !key.isEmpty else { return }
        prefs.corrections.set(key, to: replacement)
        dictation.refreshCorrections()
        aliasInput = ""
        addingAliasFor = nil
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "character.book.closed")
                .font(.system(size: 26))
                .foregroundStyle(.tertiary)
            Text(search.isEmpty ? "No learned words yet" : "No matches for “\(search)”")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            if search.isEmpty {
                Text("When Interject mishears a name, backspace and retype it while dictating—or add single or multi-word replacements above.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.04))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
    }
}

/// Compact left-aligned wrapping layout for word chips and mishearing pills.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > maxWidth {
                widest = max(widest, x - spacing)
                x = 0; y += rowHeight + spacing; rowHeight = 0
            }
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
        widest = max(widest, x > 0 ? x - spacing : 0)
        let width = proposal.width ?? widest
        return CGSize(width: width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX {
                x = bounds.minX; y += rowHeight + spacing; rowHeight = 0
            }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
        }
    }
}
