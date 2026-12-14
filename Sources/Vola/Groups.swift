import SwiftUI
import AppKit

/// Groups of collections: each collection may belong to one group, a free-text name the person types (trimmed; empty
/// is no group), the same idea and wording as the owner's other app. Stored in the collection's file as the top-level
/// `group:` right after `name:`, written only when set, so a collection without a group is written exactly as before.
/// The collection picker (`CollectionPicker`) shows a collection's group as a small pill beside its name, lists the
/// collections by group then name when there are groups, filters them by group for the session
/// (`AppModel.collectionGroupFilter`) and its search matches group names. A collection is put in a group, and a group
/// renamed, from the picker's rows and the sidebar's collection row (`GroupMenuItems`).
enum CollectionGroup {
    /// A group as stored: trimmed, line breaks and tabs inside it made spaces; empty is none.
    static func normalized(_ s: String?) -> String? {
        guard let s else { return nil }
        let one = s.components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(of: "\t", with: " ")
        let t = one.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    /// What two group names are compared by: case is ignored, so "Shop" and "shop" are one group.
    static func key(_ name: String) -> String { name.lowercased() }
    /// The filter's entry for the collections in no group (a group's key is never empty).
    static let noGroupKey = ""

    /// A collection as the picker lists it.
    struct Entry: Equatable, Identifiable {
        let id: String
        let name: String
        let group: String?
        init(id: String, name: String, group: String?) { self.id = id; self.name = name; self.group = CollectionGroup.normalized(group) }
        init(_ c: CollectionFile) { self.init(id: c.id, name: c.displayName, group: c.group) }
    }

    /// What the picker's filter offers.
    struct Summary: Equatable {
        /// Each group once (case ignored, the first spelling met in the collections' order), sorted by name.
        var groups: [String] = []
        /// Some collection has no group.
        var ungrouped = false
        var total = 0
        /// The keys the filter can tick now.
        var keys: Set<String> { Set(groups.map(CollectionGroup.key)).union(ungrouped ? [CollectionGroup.noGroupKey] : []) }
    }

    static func summary(_ entries: [Entry]) -> Summary {
        var s = Summary(total: entries.count)
        var seen = Set<String>()
        for e in entries {
            if let g = e.group { if seen.insert(key(g)).inserted { s.groups.append(g) } } else { s.ungrouped = true }
        }
        s.groups.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return s
    }

    /// The ticked keys that still mean something; none ticked is no filter.
    static func effective(_ ticked: Set<String>, _ s: Summary) -> Set<String> { ticked.intersection(s.keys) }

    /// The collections the picker lists: those of a ticked group (ticks add up; `noGroupKey` for the ones in no group;
    /// nothing ticked: all), whose name or group contains `query` (case ignored), ordered by group, then name, with
    /// the ones in no group last, when some collection has a group; otherwise in the order given (the model's own,
    /// by name).
    /// `lastUsed` (collection id → when it was last opened): the order is then last opened first, whatever the
    /// group, and the ones never opened after them by name.
    static func listed(_ entries: [Entry], ticked: Set<String>, query: String, lastUsed: [String: Double]? = nil) -> [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let shown = entries.filter { e in
            (ticked.isEmpty || ticked.contains(e.group.map(key) ?? noGroupKey))
                && (q.isEmpty || e.name.localizedCaseInsensitiveContains(q) || (e.group?.localizedCaseInsensitiveContains(q) ?? false))
        }
        if let lastUsed {
            return shown.sorted { a, b in
                let x = lastUsed[a.id] ?? 0, y = lastUsed[b.id] ?? 0
                if x != y { return x > y }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        guard entries.contains(where: { $0.group != nil }) else { return shown }
        return shown.sorted { a, b in
            switch (a.group, b.group) {
            case (nil, nil): return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case (nil, _): return false
            case (_, nil): return true
            case (let x?, let y?):
                if key(x) != key(y) { return x.localizedStandardCompare(y) == .orderedAscending }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    // MARK: colour

    /// The pills' colours: eight hues, a darker one in light mode and a lighter one in dark mode, so the text is at
    /// least 3:1 on the pill's own fill (`fillOpacity` of the same colour) over the backgrounds it is drawn on (checked
    /// by the self-test against light #FFFFFF…#DCDCDC and dark #1E1E1E…#383838, also under a selected row's tint).
    static let paletteHex: [(light: UInt32, dark: UInt32)] = [
        (0x1D58B0, 0x7FB2FF),   // blue
        (0x186432, 0x6FD08C),   // green
        (0x96480A, 0xF5A65B),   // orange
        (0x7139AA, 0xC39BFF),   // purple
        (0xA2295E, 0xFF8FC0),   // pink
        (0x0A6561, 0x5FD3CC),   // teal
        (0x735A00, 0xE8C75A),   // olive / yellow
        (0xA6231C, 0xFF8A80),   // red
    ]
    static let palette: [NSColor] = paletteHex.map { CodeTheme.dynamic($0.light, $0.dark) }
    static let fillOpacity: CGFloat = 0.14

    /// A group's place in the palette: FNV-1a of its key's UTF-8 bytes (case ignored), so a group has the same colour
    /// at every launch (Swift's own `hashValue` changes from one run to the next).
    static func colorIndex(_ name: String) -> Int {
        var h: UInt32 = 0x811C9DC5
        for b in key(name).utf8 { h = (h ^ UInt32(b)) &* 0x0100_0193 }
        return Int(h % UInt32(paletteHex.count))
    }
    static func color(_ name: String) -> NSColor { palette[colorIndex(name)] }
}

// MARK: - The pill

/// A collection's group beside its name: the name in a small capsule of the group's colour (10 pt, 5 × 1.5 pt inside,
/// the size of the sidebar's method badges).
struct GroupPill: View {
    let name: String
    static let font: CGFloat = 10
    static let padding = (horizontal: CGFloat(5), vertical: CGFloat(1.5))

    var body: some View {
        let colour = Color(nsColor: CollectionGroup.color(name))
        Text(verbatim: name)
            .font(.system(size: Self.font, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, Self.padding.horizontal)
            .padding(.vertical, Self.padding.vertical)
            .foregroundStyle(colour)
            .background(colour.opacity(CollectionGroup.fillOpacity), in: Capsule())
            .fixedSize()
            .help(String(format: L("Grupo: %@"), name))
            .accessibilityLabel(String(format: L("Grupo: %@"), name))
    }
}

// MARK: - Menus

/// "Move to Group" (No Group, the groups in use with the collection's own ticked, New Group…) and, when the collection
/// has a group, "Rename Group “name”…": the collection picker's rows and the sidebar's collection row.
struct GroupMenuItems: View {
    @Environment(AppModel.self) private var model
    let collectionID: String
    let newGroup: @MainActor () -> Void
    let renameGroup: @MainActor (String) -> Void

    var body: some View {
        let current = CollectionGroup.normalized(model.docs.first { $0.id == collectionID }?.file.group)
        let currentKey = current.map(CollectionGroup.key)
        let groups = model.collectionGroups.groups
        Menu("Mover al grupo") {
            Toggle(L("Sin grupo (menú)"), isOn: Binding(get: { currentKey == nil },
                                                       set: { on in if on { model.setGroup(collectionID, nil) } }))
            if !groups.isEmpty { Divider() }
            ForEach(groups, id: \.self) { g in
                Toggle(g, isOn: Binding(get: { currentKey == CollectionGroup.key(g) },
                                        set: { on in if on { model.setGroup(collectionID, g) } }))
            }
            Divider()
            Button("Grupo nuevo…") { newGroup() }
        }
        if let g = current {
            Button(String(format: L("Renombrar el grupo «%@»…"), g)) { renameGroup(g) }
        }
    }
}

// MARK: - Model

extension AppModel {
    /// The collections as the picker lists them.
    var collectionEntries: [CollectionGroup.Entry] { docs.map { CollectionGroup.Entry($0.file) } }
    /// The groups in use and whether some collection has none.
    var collectionGroups: CollectionGroup.Summary { CollectionGroup.summary(collectionEntries) }

    /// Puts a collection in a group (nil or empty: none). A name that differs only in case from a group in use takes
    /// that group's spelling, so one group is not listed twice.
    func setGroup(_ collectionID: String, _ name: String?) {
        var g = CollectionGroup.normalized(name)
        if let n = g, let same = collectionGroups.groups.first(where: { CollectionGroup.key($0) == CollectionGroup.key(n) }) { g = same }
        updateCollection(collectionID) { $0.group = g }
    }

    /// Renames a group on every collection that has it (case ignored; one save per collection changed). A filter that
    /// had it ticked keeps it ticked under the new name.
    func renameGroup(_ old: String, to new: String) {
        guard let n = CollectionGroup.normalized(new) else { return }
        let k = CollectionGroup.key(old)
        for d in docs where d.file.group.map(CollectionGroup.key) == k { updateCollection(d.id) { $0.group = n } }
        if collectionGroupFilter.remove(k) != nil { collectionGroupFilter.insert(CollectionGroup.key(n)) }
    }

    /// Ticks or unticks a group (its key; `CollectionGroup.noGroupKey` for no group) in the picker's filter.
    func setGroupFilter(_ key: String, _ on: Bool) {
        if on { collectionGroupFilter.insert(key) } else { collectionGroupFilter.remove(key) }
    }
}
