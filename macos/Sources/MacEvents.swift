import SwiftUI

/// Wydarzenia: trwające, dzisiejsze i jutrzejsze transmisje. Klik w trwające – oglądanie (albo wybór źródła, gdy jest ich kilka),
/// klik w nadchodzące – przypomnienie.
struct MacEvents: View {
    @ObservedObject var m = EventsModel.shared
    @ObservedObject var lib = Library.shared
    @State private var pick: LiveEvent?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let live = m.events.filter { $0.start <= now && $0.end > now }
            let endToday = Calendar.current.startOfDay(for: now).addingTimeInterval(86400)
            let today = m.events.filter { $0.start > now && $0.start < endToday }
            let tomorrow = m.events.filter { $0.start >= endToday }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        Text("Wydarzenia").font(.system(size: 22, weight: .heavy))
                        if m.loading { ProgressView().controlSize(.small) }
                        Spacer()
                        Button { Task { await m.refresh(force: true) } } label: { Label("Odśwież", systemImage: "arrow.clockwise") }.buttonStyle(MButton())
                    }
                    if !m.info.isEmpty { Text(m.info).font(.system(size: 13)).foregroundStyle(M.soft) }
                    section("TRWA TERAZ", live, now: now, live: true)
                    section("ZA CHWILĘ / DZISIAJ", Array(today.prefix(60)), now: now, live: false)
                    section("JUTRO", Array(tomorrow.prefix(60)), now: now, live: false)
                    if !m.loading && m.events.isEmpty && m.info.isEmpty {
                        Text("Brak wydarzeń w programie TV. Słowa kluczowe i kategorie ustawisz w przeglądarce (Centrum wydarzeń).").font(.system(size: 13)).foregroundStyle(M.soft)
                    }
                }
                .padding(20)
            }
        }
        .padding(.top, 28)
        .task(id: "\(lib.channels.count)|\(lib.foreignCount)") { await m.refresh() }
        .sheet(item: $pick) { e in MacEventSources(event: e) { pick = nil } }
    }

    @ViewBuilder private func section(_ title: String, _ list: [LiveEvent], now: Date, live: Bool) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                MLabel(title)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 12)], alignment: .leading, spacing: 12) {
                    ForEach(list) { e in card(e, now: now, live: live) }
                }
            }
        }
    }

    private func card(_ e: LiveEvent, now: Date, live: Bool) -> some View {
        Button {
            if e.channels.isEmpty { return }
            if live { if e.channels.count > 1 { pick = e } else { m.play(e) } } else { m.toggleReminder(e) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(e.badge.uppercased()).font(.system(size: 10, weight: .heavy)).tracking(1).foregroundStyle(M.gold).lineLimit(1)
                    Spacer()
                    if m.reminders[e.id] != nil { Image(systemName: "bell.fill").font(.system(size: 11)).foregroundStyle(M.gold) }
                    if live { Circle().fill(W.live).frame(width: 8, height: 8) }
                }
                Text(e.title).font(.system(size: 15, weight: .bold)).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 38, alignment: .topLeading)
                Text(e.detail.isEmpty ? "\(hm(e.start)) – \(hm(e.end))" : "\(hm(e.start)) · \(e.detail)").font(.system(size: 13, weight: .medium)).monospacedDigit().lineLimit(1)
                HStack(spacing: 8) {
                    if let ch = e.channels.first {
                        Logo(url: ch.icon, name: ch.name, radius: 5).frame(width: 40, height: 24)
                        Text(e.channels.count > 1 ? "\(ch.name) · źródeł: \(e.channels.count)" : ch.name).font(.system(size: 12)).foregroundStyle(M.soft).lineLimit(1)
                    } else {
                        Image(systemName: "tv.slash").font(.system(size: 11))
                        Text(e.stations.isEmpty ? "brak transmisji na liście kanałów" : "\(e.stations.prefix(3).joined(separator: ", ")) – brak na liście kanałów").font(.system(size: 12)).foregroundStyle(M.soft).lineLimit(1)
                    }
                }
                if live { ThinProgress(value: now.timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start))) }
                else if !e.channels.isEmpty { Text(m.reminders[e.id] != nil ? "Przypomnienie ustawione – klik usuwa" : "Klik – przypomnij").font(.system(size: 11)).foregroundStyle(M.dim) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(M.panel))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(M.line, lineWidth: 1))
            .opacity(e.channels.isEmpty ? 0.5 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            ForEach(Array(e.channels.prefix(14).enumerated()), id: \.offset) { _, ch in Button(m.label(e, ch)) { m.play(e, ch) } }
            if e.channels.count > 1 { Button("Porównaj źródła…") { pick = e } }
            if !live && !e.channels.isEmpty { Button(m.reminders[e.id] != nil ? "Usuń przypomnienie" : "Przypomnij") { m.toggleReminder(e) } }
        }
    }
}

/// Wybór źródła wydarzenia z porównaniem jakości i opóźnienia (ten sam pomiar co na Apple TV).
struct MacEventSources: View {
    let event: LiveEvent
    let close: () -> Void
    @ObservedObject var m = EventsModel.shared
    @ObservedObject var probe = SourceProbe.shared

    var body: some View {
        let e = m.events.first { $0.id == event.id } ?? event
        let busy = probe.runningFor == e.id
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    MLabel(e.badge.uppercased())
                    Text(e.title).font(.system(size: 20, weight: .heavy)).lineLimit(2)
                }
                Spacer()
                Button("Zamknij") { probe.cancel(); close() }.buttonStyle(MButton())
            }
            HStack(spacing: 12) {
                Button { if busy { probe.cancel() } else { probe.compare(e) } } label: {
                    Label(busy ? "Przerwij porównywanie (\(probe.progress))" : "Porównaj jakość i opóźnienie źródeł", systemImage: busy ? "stop.fill" : "speedometer")
                }
                .buttonStyle(MButton(primary: !busy))
                Text(busy ? "Każde źródło włącza się na kilka sekund – w tym czasie odczytuję zegar meczu z obrazu." : "Źródeł: \(e.channels.count). Porównanie działa, gdy nic nie gra.")
                    .font(.system(size: 12)).foregroundStyle(M.soft).lineLimit(2)
            }
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Array(e.channels.prefix(24).enumerated()), id: \.offset) { i, ch in
                        Button { probe.cancel(); close(); m.play(e, ch) } label: {
                            HStack(spacing: 12) {
                                Text("\(i + 1)").font(.system(size: 14, weight: .heavy)).monospacedDigit().frame(width: 26)
                                Logo(url: ch.icon, name: ch.name, radius: 5).frame(width: 56, height: 34)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.label(e, ch)).font(.system(size: 14, weight: .bold)).lineLimit(1)
                                    let d = probe.describe(e, ch)
                                    if !d.isEmpty { Text(d).font(.system(size: 12)).opacity(0.7).lineLimit(1) }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                        }
                        .buttonStyle(MRow())
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 640, height: 560)
        .background(M.bg)
        .onDisappear { if probe.runningFor == event.id { probe.cancel() } }
    }
}
