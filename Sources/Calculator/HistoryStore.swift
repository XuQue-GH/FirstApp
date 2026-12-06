import Foundation

struct CalcRecord: Codable, Identifiable, Equatable {
    var id: String
    var expression: String
    var result: String
    var date: Date
}

final class HistoryStore: ObservableObject {
    @Published private(set) var records: [CalcRecord] = []
    private let storageKey = "calc.history.v1"

    init() {
        load()
    }

    func add(expression: String, result: String) {
        let record = CalcRecord(id: UUID().uuidString, expression: expression, result: result, date: Date())
        records.insert(record, at: 0)
        if records.count > 120 {
            records.removeLast(records.count - 120)
        }
        save()
    }

    func delete(_ record: CalcRecord) {
        records.removeAll { $0.id == record.id }
        save()
    }

    func clearAll() {
        records.removeAll()
        save()
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let list = try? JSONDecoder().decode([CalcRecord].self, from: data) else {
            records = []
            return
        }
        records = list
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
    }
}
