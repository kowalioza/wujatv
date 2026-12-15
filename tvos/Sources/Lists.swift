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
    @State private var sel: Set<String> = []

    private var key: String { store.editKey(sec, "cats") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if cats.count > 14 { TextField("Szukaj kategorii…", text: $query).font(.system(size: 24)) }
            if editMode {
                BulkBar(count: sel.count,
                        all: { sel = Set(rows.map { $0.id }.filter { !$0.hasPrefix("*") }) }, none: { sel = [] },
                        hide: { store.setHidden(key, sel, true) }, show: { store.setHidden(key, sel, false) },
                        top: { store.moveToTop(key, all: store.apply(key, cats, id: { $0.id }, showHidden: true).map { $0.id }, sel) })
            }
            ScrollViewReader { sv in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(rows) { r in
                            Button { tap(r) } label: {
                                HStack(spacing: 12) {
                                    // ikona tylko tam, gdzie coś znaczy (edycja, ulubione, ukryta, przypięta)
                                    if let i = catIcon(r) { Image(systemName: i).font(.system(size: 22)).frame(width: 30).foregroundStyle(.secondary) }
                                    Text(r.name).font(.system(size: 27, weight: .medium)).lineLimit(1).opacity(r.hidden ? 0.45 : 1)
                                    Spacer(minLength: 4)
                                    if let n = r.count { Text("\(n)").font(.system(size: 23, weight: .medium)).foregroundStyle(.secondary).monospacedDigit() }
                                }
                            }
                            .buttonStyle(CategoryStyle(selected: selected == r.id))
                            .contextMenu {
                                if !r.id.hasPrefix("*") {
                                    Button(r.pinned ? "Odepnij" : "📌 Przypnij na górę") { store.togglePin(sec, r.id) }
                                    Button(r.hidden ? "Pokaż na liście" : "Ukryj na liście") { store.toggleHidden(key, r.id) }
                                    Button("Zmień nazwę lub przesuń…") { openEdit(r) }
                                }
                            }
                            .id(r.id)
                        }
                    }
                    .padding(.horizontal, 4).padding(.vertical, 8)
                }
                .onAppear { sv.scrollTo(selected, anchor: .center) }
            }
        }
        .focusSection()
        .editDialogs($editTarget)
        .task(id: "\(cats.count)|\(store.editsVersion)|\(query)|\(editMode)|\(counts.count)") { rebuild() }
        .onChange(of: editMode) { _ in sel = [] }
    }

    private func catIcon(_ r: CatRow) -> String? {
        if editMode && !r.id.hasPrefix("*") { return sel.contains(r.id) ? "checkmark.circle.fill" : "circle" }
        if r.id == "*fav" { return "star.fill" }
        if r.hidden { return "eye.slash" }
        if r.pinned { return "pin.fill" }
        return nil
    }

    private func tap(_ r: CatRow) {
        if editMode && !r.id.hasPrefix("*") { if sel.contains(r.id) { sel.remove(r.id) } else { sel.insert(r.id) }; return }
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
        var out = [CatRow(id: "*fav", name: "Ulubione", count: favCount, pinned: false, hidden: false),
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

/// Wiersz kategorii: wybrana – złoty tekst, fokus – białe tło i ciemny tekst (bez powiększania listy).
struct CategoryStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View { TVCategoryStyle(selected: selected).makeBody(configuration: configuration) }
}

/// Działania na wielu zaznaczonych pozycjach w trybie edycji list.
struct BulkBar: View {
    let count: Int
    let all: () -> Void
    let none: () -> Void
    let hide: () -> Void
    let show: () -> Void
    let top: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                b("checkmark.circle.fill", all); b("circle", none); b("eye.slash", hide); b("eye", show); b("arrow.up.to.line", top)
            }
            Text(count == 0 ? "Zaznacz pozycje (OK) albo wszystkie ✓ · potem: ukryj, pokaż, na górę" : "Zaznaczono: \(count)")
                .font(.system(size: 19)).foregroundStyle(TV.text2).lineLimit(1)
        }
        .padding(.horizontal, 12)
        .focusSection()
    }
    private func b(_ icon: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Image(systemName: icon) }.buttonStyle(CircleStyle(size: 58))
    }
}

/// Pasek sekcji: wyszukiwanie + „Edytuj listy”.
struct SectionBar: View {
    let placeholder: String
    @Binding var query: String
    @Binding var editMode: Bool
    var body: some View {
        HStack(spacing: 24) {
            TextField(placeholder, text: $query).font(.system(size: 24)).frame(maxWidth: 900)
            Button { editMode.toggle() } label: { Label(editMode ? "Gotowe" : "Edytuj", systemImage: editMode ? "checkmark" : "slider.horizontal.3") }
                .buttonStyle(TVButtonStyle(kind: editMode ? .primary : .secondary, size: 24))
                .fixedSize()
            if editMode {
                Text("OK zaznacza · przytrzymaj OK: nazwa i kolejność").font(.system(size: 20)).foregroundStyle(TV.text2).lineLimit(1)
            }
            Spacer()
        }
        .focusSection()
    }
}
