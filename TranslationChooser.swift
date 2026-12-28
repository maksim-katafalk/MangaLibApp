import SwiftUI

struct TranslationChooser:View {
    let groups:[TranslationGroup]
    let active:Set<String>
    let picks:Set<String>
    let apply:(Set<String>) -> Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            List {
                Section {
                    Button { apply([]) } label: {
                        Label("Автоматически",systemImage:picks.isEmpty ? "checkmark.circle.fill" : "circle")
                    }
                    Button { apply(["*"]) } label: {
                        Label("Все переводы",systemImage:picks.contains("*") ? "checkmark.circle.fill" : "circle")
                    }
                } footer: {
                    Text("В автоматическом режиме продолжаем ваш перевод. Если истории нет, показываем команду с наибольшим числом глав.")
                }
                Section {
                    ForEach(groups) { group in
                        let on = active.contains(group.id)
                        Button {
                            var updated = active
                            if picks.contains("*") { updated = [group.id] }
                            else if on { updated.remove(group.id) }
                            else { updated.insert(group.id) }
                            apply(updated)
                        } label: {
                            HStack {
                                Image(systemName:on ? "checkmark.circle.fill" : "circle").foregroundStyle(.tint)
                                Text(group.label).foregroundStyle(.primary)
                                Spacer()
                                Text("\(group.count)").foregroundStyle(.secondary).monospacedDigit()
                            }.contentShape(Rectangle())
                        }.accessibilityAddTraits(on ? .isSelected : [])
                    }
                } header: { Text("Переводчики") } footer: {
                    Text("Можно выбрать несколько переводов. Справа указано число глав. Если снять последнюю отметку, включится автовыбор.")
                }
            }.oledSurface().navigationTitle("Перевод").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Готово") { dismiss() } } }
        }.presentationDetents([.medium,.large])
    }
}
