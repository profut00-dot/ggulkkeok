import SwiftUI
import UserNotifications

// MARK: - Model

struct Supplement: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var time: Date?          // 시/분만 사용
}

private struct Saved: Codable {
    var items: [Supplement]
    var checked: [UUID]
    var day: String
}

// MARK: - Store (저장 + 하루 리셋 + 알림 예약)

final class Store: ObservableObject {
    static let maxItems = 10
    static let graceMinutes = 10            // 설정 시간 + 10분 지나도 안 먹으면 알림
    private let key = "ggulkkeok.v1"

    @Published var items: [Supplement] { didSet { persist() } }
    @Published var checked: Set<UUID> { didSet { persist() } }
    private var day: String

    init() {
        let today = Store.dayString(Date())
        if let data = UserDefaults.standard.data(forKey: "ggulkkeok.v1"),
           let s = try? JSONDecoder().decode(Saved.self, from: data) {
            items = s.items
            checked = (s.day == today) ? Set(s.checked) : []
        } else {
            items = [
                Supplement(name: "비타민C", time: Store.time(9, 0)),
                Supplement(name: "오메가3", time: Store.time(13, 0)),
                Supplement(name: "유산균", time: Store.time(21, 0))
            ]
            checked = []
        }
        day = today
    }

    static func time(_ h: Int, _ m: Int) -> Date {
        Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: Date()) ?? Date()
    }

    static func dayString(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    private func persist() {
        let s = Saved(items: items, checked: Array(checked), day: day)
        if let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: key)
        }
        scheduleNotifications()
    }

    /// 날짜가 바뀌었으면 체크만 초기화 (목록은 유지)
    func rolloverIfNeeded() {
        let today = Store.dayString(Date())
        if day != today {
            day = today
            checked = []
        }
    }

    func toggle(_ item: Supplement) {
        rolloverIfNeeded()
        if checked.contains(item.id) { checked.remove(item.id) } else { checked.insert(item.id) }
    }

    func add(name: String, time: Date?) {
        guard items.count < Store.maxItems else { return }
        items.append(Supplement(name: name, time: time))
    }

    func remove(at offsets: IndexSet) {
        let ids = offsets.map { items[$0].id }
        items.remove(atOffsets: offsets)
        ids.forEach { checked.remove($0) }
    }

    func isLate(_ item: Supplement, now: Date = Date()) -> Bool {
        guard let t = item.time, !checked.contains(item.id) else { return false }
        let c = Calendar.current.dateComponents([.hour, .minute], from: t)
        guard let due = Calendar.current.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: now)
        else { return false }
        return now >= due.addingTimeInterval(Double(Store.graceMinutes) * 60)
    }

    /// 앞으로 6일치 알림을 미리 예약 (iOS 예약 한도 64개 → 10개 × 6일 = 60개)
    /// 오늘 이미 체크한 영양제는 오늘 알림을 건너뜀. 앱을 열 때마다 다시 예약돼요.
    func scheduleNotifications() {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        let cal = Calendar.current
        let now = Date()

        for item in items {
            guard let t = item.time else { continue }
            let hm = cal.dateComponents([.hour, .minute], from: t)
            for offset in 0..<6 {
                guard let base = cal.date(byAdding: .day, value: offset, to: now),
                      let due = cal.date(bySettingHour: hm.hour ?? 0, minute: hm.minute ?? 0, second: 0, of: base)
                else { continue }
                let fire = due.addingTimeInterval(Double(Store.graceMinutes) * 60)
                if fire <= now { continue }
                if offset == 0 && checked.contains(item.id) { continue }

                let content = UNMutableNotificationContent()
                content.title = "꿀꺽 🍯"
                content.body = "\(item.name) 먹을 시간이 지났어요"
                content.sound = .default

                let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                center.add(UNNotificationRequest(identifier: "\(item.id.uuidString)-\(offset)",
                                                 content: content, trigger: trigger))
            }
        }
    }
}

// MARK: - App

@main
struct GgulkkeokApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

// MARK: - UI

struct ContentView: View {
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var scenePhase
    @State private var editing = false
    @State private var newName = ""
    @State private var useTime = true
    @State private var newTime = Store.time(9, 0)

    private let honey = Color(red: 0.95, green: 0.65, blue: 0.09)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            let late = store.items.filter { store.isLate($0, now: now) }
            let done = store.items.filter { store.checked.contains($0.id) }.count
            let total = store.items.count

            NavigationStack {
                List {
                    progressSection(done: done, total: total, late: late)
                    itemsSection(now: now)
                    if editing { addSection }
                }
                .navigationTitle("꿀꺽")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(editing ? "완료" : "편집") { withAnimation { editing.toggle() } }
                    }
                }
            }
            .tint(honey)
            .onChange(of: context.date) { _ in store.rolloverIfNeeded() }
        }
        .onAppear {
            UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
            store.rolloverIfNeeded()
            store.scheduleNotifications()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                store.rolloverIfNeeded()
                store.scheduleNotifications()
            }
        }
    }

    // MARK: sections

    private func progressSection(done: Int, total: Int, late: [Supplement]) -> some View {
        let all = total > 0 && done == total
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("오늘의 영양제")
                    Spacer()
                    Text("\(done)/\(total)").font(.title2.bold())
                }
                ProgressView(value: total == 0 ? 0 : Double(done) / Double(total))
                    .tint(all ? .green : honey)
                Text(total == 0 ? "" : (all ? "오늘도 꿀꺽 완료! 🍯" : "\(total - done)개 남았어요"))
                    .font(.subheadline)
                    .foregroundColor(all ? .green : .secondary)
            }
            .padding(.vertical, 4)

            if !late.isEmpty {
                Label("아직 안 먹었어요: " + late.map { $0.name }.joined(separator: ", "),
                      systemImage: "alarm")
                    .font(.subheadline.bold())
                    .foregroundColor(.red)
            }
        }
    }

    private func itemsSection(now: Date) -> some View {
        Section {
            if store.items.isEmpty {
                Text("편집을 눌러 먹는 영양제를 추가해 보세요.").foregroundColor(.secondary)
            }
            ForEach(store.items) { item in
                let on = store.checked.contains(item.id)
                let isLate = store.isLate(item, now: now)
                HStack(spacing: 12) {
                    Button {
                        store.toggle(item)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                .font(.title2)
                                .foregroundColor(on ? .green : .secondary)
                            Text(item.name)
                                .strikethrough(on)
                                .foregroundColor(on ? .secondary : .primary)
                            Spacer()
                            if !editing, let t = item.time {
                                Label { Text(t, style: .time) } icon: { Image(systemName: "alarm") }
                                    .font(.footnote)
                                    .foregroundColor(isLate ? .red : .secondary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if editing { timeEditor(item) }
                }
                .padding(.vertical, 4)
            }
            .onDelete(perform: store.remove)
        }
    }

    private var addSection: some View {
        Section(footer: Text("\(store.items.count)/\(Store.maxItems)개 등록됨")) {
            if store.items.count < Store.maxItems {
                TextField("영양제 이름 (예: 비타민D)", text: $newName)
                Toggle("복용 시간 알림", isOn: $useTime)
                if useTime {
                    DatePicker("시간", selection: $newTime, displayedComponents: .hourAndMinute)
                }
                Button("추가") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    store.add(name: name, time: useTime ? newTime : nil)
                    newName = ""
                }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            } else {
                Text("최대 \(Store.maxItems)개까지 추가할 수 있어요").foregroundColor(.secondary)
            }
        }
    }

    // MARK: time editing

    @ViewBuilder
    private func timeEditor(_ item: Supplement) -> some View {
        if item.time != nil {
            DatePicker("", selection: timeBinding(item.id), displayedComponents: .hourAndMinute)
                .labelsHidden()
            Button { setTime(item.id, nil) } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless)
        } else {
            Button("시간 추가") { setTime(item.id, Store.time(9, 0)) }
                .buttonStyle(.borderless)
        }
    }

    private func timeBinding(_ id: UUID) -> Binding<Date> {
        Binding(
            get: { store.items.first { $0.id == id }?.time ?? Date() },
            set: { setTime(id, $0) }
        )
    }

    private func setTime(_ id: UUID, _ t: Date?) {
        if let i = store.items.firstIndex(where: { $0.id == id }) {
            store.items[i].time = t
        }
    }
}
