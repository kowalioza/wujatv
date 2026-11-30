import SwiftUI

// MARK: - Edycja list (ukrywanie, zmiana nazwy, kolejność) – jak „Edytuj listy” w wersji Windows

struct EditTarget: Identifiable {
    let id = UUID()
    let key: String          // ukryte i nazwy
    let orderKey: String     // kolejność
    let itemId: String
    let name: String
    let ids: [String]        // pełna bieżąca kolejność (z ukrytymi)
    let hidden: Bool
}

struct EditDialogs: ViewModifier {
    @Binding var target: EditTarget?
    @EnvironmentObject var store: Store
    @State private var renaming: EditTarget?
    @State private var newName = ""

    func body(content: Content) -> some View {
        content
            .confirmationDialog(target?.name ?? "", isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } }), titleVisibility: .visible) {
                if let t = target {
                    Button(t.hidden ? "Pokaż na liście" : "Ukryj na liście") { store.toggleHidden(t.key, t.itemId) }
                    Button("Zmień nazwę…") { newName = t.name; renaming = t }
                    Button("Przesuń w górę") { store.move(t.orderKey, ids: t.ids, t.itemId, by: -1) }
                    Button("Przesuń w dół") { store.move(t.orderKey, ids: t.ids, t.itemId, by: 1) }
                    Button("Przesuń o 10 w górę") { store.move(t.orderKey, ids: t.ids, t.itemId, by: -10) }
                    Button("Przesuń o 10 w dół") { store.move(t.orderKey, ids: t.ids, t.itemId, by: 10) }
                    Button("Na początek listy") { store.move(t.orderKey, ids: t.ids, t.itemId, by: Int.min) }
                    Button("Na koniec listy") { store.move(t.orderKey, ids: t.ids, t.itemId, by: Int.max) }
                    Button("Anuluj", role: .cancel) {}
                }
            }
            .alert("Zmień nazwę", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Nazwa", text: $newName)
                Button("Zapisz") { if let r = renaming { store.rename(r.key, r.itemId, newName) }; renaming = nil }
                Button("Przywróć oryginalną") { if let r = renaming { store.rename(r.key, r.itemId, nil) }; renaming = nil }
                Button("Anuluj", role: .cancel) { renaming = nil }
            }
    }
}

extension View {
    func editDialogs(_ t: Binding<EditTarget?>) -> some View { modifier(EditDialogs(target: t)) }
}

// MARK: - Kolumna kategorii (Live TV, Filmy, Seriale)

struct CatRow: Identifiable, Equatable {
    let id: String
    let name: String
    let count: Int?
    let pinned: Bool
    let hidden: Bool
}

struct CategoryColumn: View {
    let sec: String
    let cats: [Category]
    let counts: [String: Int]
    let total: Int
    @Binding var selected: String
    let editMode: Bool
    @EnvironmentObject var store: Store
    @State private var query = ""
    @State private var rows: [CatRow] = []
    @State private var editTarget: EditTarget?

    private var key: String { store.editKey(sec, "cats") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Szukaj kategorii…", text: $query).font(.system(size: 24))
            ScrollViewReader { sv in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(rows) { r in
                            Button { tap(r) } label: {
                                HStack(spacing: 10) {
                                    if r.pinned { Text("📌").font(.system(size: 16)) }
                                    if r.hidden { Image(systemName: "eye.slash").font(.system(size: 18)).foregroundStyle(T.muted) }
                                    Text(r.name).font(.system(size: 24, weight: .semibold)).lineLimit(1)
                                        .foregroundStyle(r.hidden ? T.muted : (selected == r.id ? Color(red: 1, green: 0.7, blue: 0.42) : T.text))
                                    Spacer(minLength: 4)
                                    if let n = r.count { Text("\(n)").font(.system(size: 19, weight: .semibold)).foregroundStyle(T.muted).monospacedDigit() }
                                }
                            }
                            .buttonStyle(CardStyle(selected: selected == r.id, radius: 12, padH: 16, padV: 10, fireWhenSelected: false))
                            .contextMenu {
                                if !r.id.hasPrefix("*") {
                                    Button(r.pinned ? "Odepnij" : "📌 Przypnij na górę") { store.togglePin(sec, r.id) }
                                    Button(r.hidden ? "Pokaż na liście" : "Ukryj na liście") { store.toggleHidden(key, r.id) }
                                    Button("Edytuj…") { openEdit(r) }
                                }
                            }
                            .id(r.id)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                }
                .onAppear { sv.scrollTo(selected, anchor: .center) }
            }
        }
        .focusSection()
        .editDialogs($editTarget)
        .task(id: "\(cats.count)|\(store.editsVersion)|\(query)|\(editMode)|\(counts.count)") { rebuild() }
    }

    private func tap(_ r: CatRow) {
        if editMode && !r.id.hasPrefix("*") { openEdit(r); return }
        selected = r.id
        if !r.id.hasPrefix("*") { store.touchCat(sec, r.id) }
    }

    private func openEdit(_ r: CatRow) {
        let ids = store.apply(key, cats, id: { $0.id }, showHidden: true).map { $0.id }
        editTarget = EditTarget(key: key, orderKey: key, itemId: r.id, name: r.name, ids: ids, hidden: r.hidden)
    }

    private func rebuild() {
        let e = store.edit(key)
        let ordered = store.apply(key, cats, id: { $0.id }, showHidden: editMode)
        let pins = editMode ? [] : (store.pins[store.key(sec)] ?? [])
        let favCount = (store.favs[store.key(sec)] ?? []).count
        var out = [CatRow(id: "*fav", name: "★ Ulubione", count: favCount, pinned: false, hidden: false),
                   CatRow(id: "*all", name: "Wszystkie", count: total, pinned: false, hidden: false)]
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        var pinned: [CatRow] = [], rest: [CatRow] = []
        for c in ordered {
            let name = e.names[c.id] ?? c.name
            if !q.isEmpty && !fold(name).contains(q) { continue }
            let r = CatRow(id: c.id, name: name, count: counts[c.id], pinned: pins.contains(c.id), hidden: e.hidden.contains(c.id))
            if r.pinned { pinned.append(r) } else { rest.append(r) }
        }
        pinned.sort { (pins.firstIndex(of: $0.id) ?? 0) < (pins.firstIndex(of: $1.id) ?? 0) }
        out += pinned + rest
        if rows != out { rows = out }
    }
}

/// Pasek górny sekcji: wyszukiwanie + „Edytuj listy”.
struct TopBar: View {
    let placeholder: String
    @Binding var query: String
    @Binding var editMode: Bool
    var body: some View {
        HStack(spacing: 24) {
            TextField(placeholder, text: $query).font(.system(size: 24)).frame(maxWidth: 900)
            Button { editMode.toggle() } label: {
                Text(editMode ? "✓ Gotowe" : "Edytuj listy").font(.system(size: 22, weight: .semibold))
            }
            .buttonStyle(CardStyle(selected: editMode, radius: 12, padH: 22, padV: 12))
            if editMode {
                Text("Wybierz kategorię lub pozycję, aby ją ukryć, przenieść lub zmienić nazwę").font(.system(size: 20)).foregroundStyle(T.text2)
            }
            Spacer()
        }
        .focusSection()
    }
}
