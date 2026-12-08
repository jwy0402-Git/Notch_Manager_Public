import Foundation
import Combine

// MARK: - MenuBarPinStore
//
// 사용자가 메뉴바에 고정한 항목과 그 순서의 단일 소유자.
// 자동 추천·사용 빈도 정렬은 하지 않는다 — 명시적 고정과 사용자가 정한 순서만 반영한다.
//
// 저장 형식: 전체 고정 항목을 하나의 순서 배열(JSON)로 저장한다. 분류별 순서는
// 이 배열에서 같은 분류 항목의 상대 순서다.

final class MenuBarPinStore: ObservableObject {

    static let defaultsKey = "menuBarQuickLaunchPins_v1"

    @Published private(set) var pins: [QuickLaunchPin] = []

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pins = Self.load(from: defaults)
    }

    // MARK: 조회

    func isPinned(_ pin: QuickLaunchPin) -> Bool {
        pins.contains { $0.id == pin.id }
    }

    func pins(in category: QuickLaunchCategory) -> [QuickLaunchPin] {
        pins.filter { $0.category == category }
    }

    /// 같은 분류 안에서 offset(-1 위, +1 아래)만큼 옮길 수 있는지.
    func canMove(id: String, by offset: Int) -> Bool {
        swapTarget(for: id, by: offset) != nil
    }

    // MARK: 변경

    /// 끝에 추가한다. 이미 고정돼 있으면 아무것도 하지 않는다.
    func pin(_ pin: QuickLaunchPin) {
        guard pin.category != nil, !isPinned(pin) else { return }
        pins.append(pin)
        save()
    }

    func unpin(id: String) {
        guard pins.contains(where: { $0.id == id }) else { return }
        pins.removeAll { $0.id == id }
        save()
    }

    func toggle(_ pin: QuickLaunchPin) {
        if isPinned(pin) { unpin(id: pin.id) } else { self.pin(pin) }
    }

    /// 같은 분류의 이웃 항목과 자리를 바꾼다. 다른 분류 항목의 위치는 바뀌지 않는다.
    func move(id: String, by offset: Int) {
        guard let (from, to) = swapTarget(for: id, by: offset) else { return }
        pins.swapAt(from, to)
        save()
    }

    // MARK: 내부

    private func swapTarget(for id: String, by offset: Int) -> (Int, Int)? {
        guard offset != 0,
              let from = pins.firstIndex(where: { $0.id == id }),
              let category = pins[from].category else { return nil }
        let sameCategory = pins.indices.filter { pins[$0].category == category }
        guard let position = sameCategory.firstIndex(of: from) else { return nil }
        let target = position + offset
        guard sameCategory.indices.contains(target) else { return nil }
        return (from, sameCategory[target])
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(pins) else {
            NSLog("[QuickLaunch] pin encode failed")
            return
        }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    /// 손상되거나 알 수 없는 항목은 건너뛰고 나머지는 살린다 (버전 호환).
    private static func load(from defaults: UserDefaults) -> [QuickLaunchPin] {
        guard let data = defaults.data(forKey: defaultsKey),
              let entries = try? JSONDecoder().decode([LossyPin].self, from: data) else { return [] }
        var seen = Set<String>()
        return entries.compactMap(\.pin).filter { pin in
            guard pin.category != nil else { return false }
            return seen.insert(pin.id).inserted
        }
    }

    private struct LossyPin: Decodable {
        let pin: QuickLaunchPin?
        init(from decoder: Decoder) throws {
            pin = try? QuickLaunchPin(from: decoder)
        }
    }
}
