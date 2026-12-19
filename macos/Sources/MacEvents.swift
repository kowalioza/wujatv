import SwiftUI

/// Wydarzenia: trwające, dzisiejsze i jutrzejsze transmisje. Klik w trwające – oglądanie (albo wybór źródła, gdy jest ich kilka),
/// klik w nadchodzące – przypomnienie.
struct MacEvents: View {
    @ObservedObject var m = EventsModel.shared
    @ObservedObject var lib = Library.shared
    @Environment(\.macCompact) private var compact
    @State private var pick: LiveEvent?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let live = m.events.filter { $0.start <= now && $0.end > now }
            let endToday = Calendar.current.startOfDay(for: now).addingTimeInterval(86400)
            let today = m.events.filter { $0.start > now && $0.start < endToday }
            let tomorrow = m.events.filter { $0.start >= endToday }
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    HStack(spacing: 12) {
                        Text(summary(live: live.count, today: today.count, tomorrow: tomorrow.count)).font(MFont.meta).foregroundStyle(M.text2)
                        if m.loading { ProgressView().controlSize(.small) }
                        Spacer()
                        Button { Task { await m.refresh(force: true) } } label: { Label("Odśwież", systemImage: "arrow.clockwise") }.buttonStyle(MButton()).disabled(m.loading)
                    }
                    if !m.info.isEmpty { Text(m.info).font(MFont.meta).foregroundStyle(M.text2) }
                    section("Trwa teraz", live, now: now, live: true)
                    section("Za chwilę i dzisiaj", Array(today.prefix(60)), now: now, live: false)
                    section("Jutro", Array(tomorrow.prefix(60)), now: now, live: false)
                    if !m.loading && m.events.isEmpty && m.info.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "calendar.badge.exclamationmark").font(.system(size: 34, weight: .light)).foregroundStyle(M.text3)
                            Text("Brak wydarzeń w programie TV").font(.system(size: 16, weight: .semibold))
                            Text("Słowa kluczowe i kategorie ustawisz w przeglądarce (Centrum wydarzeń).").font(MFont.meta).foregroundStyle(M.text2)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 60)
                    }
                }
                .padding(.horizontal, compact ? 24 : 36).padding(.top, 2).padding(.bottom, 32)
            }
        }
        .task(id: "\(lib.channels.count)|\(lib.foreignCount)") { await m.refresh() }
        .sheet(item: $pick) { e in MacEventSources(event: e) { pick = nil } }
    }

    private func summary(live: Int, today: Int, tomorrow: Int) -> String {
        var a: [String] = []
        if live > 0 { a.append("trwa: \(live)") }
        if today > 0 { a.append("dziś: \(today)") }
        if tomorrow > 0 { a.append("jutro: \(tomorrow)") }
        return a.isEmpty ? "Transmisje sportowe z Twoich list" : "Transmisje – " + a.joined(separator: " · ")
    }

    @ViewBuilder private func section(_ title: String, _ list: [LiveEvent], now: Date, live: Bool) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Text(title).font(MFont.section)
                    Text("\(list.count)").font(.system(size: 13, weight: .medium)).foregroundStyle(M.text3).monospacedDigit()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 270, maximum: 380), spacing: 16)], alignment: .leading, spacing: 16) {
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
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if live { MLiveBadge() } else {
                        Text(hm(e.start)).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(M.goldHi)
                    }
                    Text(e.badge.uppercased()).font(MFont.caps).tracking(1).foregroundStyle(M.text3).lineLimit(1)
                    Spacer(minLength: 4)
                    if m.reminders[e.id] != nil { Image(systemName: "bell.fill").font(.system(size: 12)).foregroundStyle(M.gold).help("Przypomnienie ustawione") }
                }
                Text(e.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(M.text).lineLimit(2).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                Text(e.detail.isEmpty ? "\(hm(e.start)) – \(hm(e.end))" : "\(hm(e.start)) – \(hm(e.end)) · \(e.detail)").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(M.text2).lineLimit(1)
                HStack(spacing: 8) {
                    if let ch = e.channels.first {
                        Logo(url: ch.icon, name: ch.name, radius: 5).frame(width: 42, height: 24)
                        Text(ch.name).font(.system(size: 12)).foregroundStyle(Color(hex: "#D0D0D6")).lineLimit(1)
                        if e.channels.count > 1 {
                            Text("+\(e.channels.count - 1)").font(.system(size: 11, weight: .semibold)).foregroundStyle(M.text2)
                                .padding(.horizontal, 6).frame(height: 18).background(Capsule().fill(Color.white.opacity(0.08)))
                                .help("Źródeł: \(e.channels.count)")
                        }
                    } else {
                        Image(systemName: "tv.slash").font(.system(size: 11)).foregroundStyle(M.text3)
                        Text(e.stations.isEmpty ? "brak transmisji na liście kanałów" : "\(e.stations.prefix(3).joined(separator: ", ")) – brak na liście kanałów").font(.system(size: 12)).foregroundStyle(M.text3).lineLimit(1)
                    }
                }
                if live { MProgress(value: now.timeIntervalSince(e.start) / max(1, e.end.timeIntervalSince(e.start))) }
                else if !e.channels.isEmpty { Text(m.reminders[e.id] != nil ? "Przypomnienie ustawione – klik usuwa" : "Klik – przypomnij").font(.system(size: 11)).foregroundStyle(M.text3) }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .opacity(e.channels.isEmpty ? 0.5 : 1)
        }
        .buttonStyle(MCardButton())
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
    @ObservedObject var player = PlayerModel.shared

    var body: some View {
        let e = m.events.first { $0.id == event.id } ?? event
        let busy = probe.runningFor == e.id
        // pomiar potrzebuje wolnego połączenia u dostawcy – na Macu coś zwykle gra w pasku na dole, więc najpierw je zatrzymujemy
        let playing = player.kind != .none
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    MLabel(e.badge)
                    Text(e.title).font(.system(size: 22, weight: .bold)).lineLimit(2)
                    Text("\(hm(e.start)) – \(hm(e.end))").font(MFont.meta).monospacedDigit().foregroundStyle(M.text2)
                }
                Spacer()
                Button { probe.cancel(); close() } label: { Image(systemName: "xmark") }.buttonStyle(MIconButton(size: 32)).help("Zamknij")
            }
            HStack(spacing: 12) {
                Button {
                    if busy { probe.cancel() }
                    else {
                        if playing { player.stop() }
                        probe.compare(e)
                    }
                } label: {
                    Label(busy ? "Przerwij porównywanie (\(probe.progress))" : (playing ? "Zatrzymaj odtwarzanie i porównaj źródła" : "Porównaj jakość i opóźnienie źródeł"),
                          systemImage: busy ? "stop.fill" : "speedometer")
                }
                .buttonStyle(MButton(primary: !busy))
                Text(busy ? "Każde źródło włącza się na kilka sekund – w tym czasie odczytuję zegar meczu z obrazu."
                     : (playing ? "Źródeł: \(e.channels.count). Pomiar potrzebuje wolnego połączenia, więc bieżące odtwarzanie zostanie zatrzymane."
                        : "Źródeł: \(e.channels.count). Każde źródło sprawdzam przez kilka sekund."))
                    .font(.system(size: 12)).foregroundStyle(M.text2).lineLimit(2)
            }
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(Array(e.channels.prefix(SourceProbe.maxSources).enumerated()), id: \.offset) { i, ch in
                        Button { probe.cancel(); close(); m.play(e, ch) } label: {
                            HStack(spacing: 12) {
                                Text("\(i + 1)").font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(M.text3).frame(width: 24)
                                Logo(url: ch.icon, name: ch.name, radius: 6).frame(width: 58, height: 34)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(m.label(e, ch)).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                    let d = probe.describe(e, ch)
                                    if !d.isEmpty { Text(d).font(.system(size: 12)).foregroundStyle(M.text2).lineLimit(1) }
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "play.fill").font(.system(size: 11)).foregroundStyle(M.text3)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 8)
                        }
                        .buttonStyle(MRow(radius: 10))
                    }
                }
            }
        }
        .padding(24)
        .frame(width: 660, height: 580)
        .background(M.side)
        .onDisappear { if probe.runningFor == event.id { probe.cancel() } }
    }
}
