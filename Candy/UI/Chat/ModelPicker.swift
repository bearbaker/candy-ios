import SwiftUI
import UIKit

/// The small "Claude Sonnet · High" button above the message box. Opens the model picker.
struct ModelPill: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "sparkles").font(.system(size: 11, weight: .semibold))
                Text(label).font(CandyFont.labelSmall).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(Palette.onSurfaceVariant)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Palette.containerHigh, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model: \(label)")
        .accessibilityHint("Changes the model and effort for this chat")
    }
}

/// Pick this chat's model and effort. Every tap applies right away (from the agent's next step);
/// a model with effort levels shows them under its name.
struct ModelPickerSheet: View {
    let model: ChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [ModelInfo] { ModelChoice.search(model.models, query) }

    private var recents: [ModelInfo] {
        guard query.isEmpty else { return [] }
        return AppContainer.shared.settings.recentModels.compactMap { ref in model.models.first { $0.ref == ref } }
    }

    var body: some View {
        NavigationStack {
            List {
                if model.models.isEmpty {
                    status
                } else {
                    if !recents.isEmpty {
                        Section("Recent") {
                            ForEach(recents) { row($0, expand: true) }
                        }
                    }
                    let recentRefs = Set(recents.map(\.ref))
                    ForEach(ModelChoice.byProvider(filtered)) { section in
                        Section(ModelChoice.providerName(section.provider)) {
                            ForEach(section.models) { row($0, expand: !recentRefs.contains($0.ref)) }
                        }
                    }
                    if filtered.isEmpty {
                        Text("No models match “\(query)”.")
                            .font(CandyFont.bodyMedium)
                            .foregroundStyle(Palette.onSurfaceVariant)
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
            .navigationTitle("Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.font(CandyFont.label)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { model.loadModels() }
    }

    @ViewBuilder
    private var status: some View {
        if let error = model.modelsError {
            VStack(alignment: .leading, spacing: 8) {
                Text("Couldn't load models. \(error)").font(CandyFont.bodyMedium)
                Button("Try again") { model.loadModels(force: true) }.font(CandyFont.label)
            }
            .padding(.vertical, 4)
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text("Loading models…").font(CandyFont.bodyMedium).foregroundStyle(Palette.onSurfaceVariant)
            }
        }
    }

    /// One model. The chat's current model shows a check and, if it has them, its effort levels.
    private func row(_ info: ModelInfo, expand: Bool) -> some View {
        let selected = info.ref == model.currentModel
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                UISelectionFeedbackGenerator().selectionChanged()
                if !selected {
                    model.chooseModel(info, variant: ModelChoice.carryOver(model.currentVariant, to: info))
                }
                // Nothing more to choose for a model without effort levels.
                if info.variants.isEmpty { dismiss() }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.name)
                            .font(CandyFont.body)
                            .foregroundStyle(Palette.onBackground)
                        if !query.isEmpty {
                            Text(ModelChoice.providerName(info.providerID))
                                .font(CandyFont.labelSmall)
                                .foregroundStyle(Palette.onSurfaceVariant)
                        }
                    }
                    Spacer(minLength: 8)
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Palette.primary)
                    } else if !info.variants.isEmpty {
                        Text("\(info.variants.count) efforts")
                            .font(CandyFont.labelSmall)
                            .foregroundStyle(Palette.onSurfaceVariant)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])

            if selected && expand && !info.variants.isEmpty {
                efforts(info)
            }
        }
        .padding(.vertical, 2)
    }

    private func efforts(_ info: ModelInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(nil, info)
                    ForEach(info.variants, id: \.self) { chip($0, info) }
                }
            }
            Text("More effort thinks longer: better for hard problems, but slower.")
                .font(CandyFont.labelSmall)
                .foregroundStyle(Palette.onSurfaceVariant)
        }
    }

    private func chip(_ variant: String?, _ info: ModelInfo) -> some View {
        let on = model.currentModel == info.ref && model.currentVariant == variant
        return Button {
            UISelectionFeedbackGenerator().selectionChanged()
            if !on { model.chooseModel(info, variant: variant) }
            Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                dismiss()
            }
        } label: {
            Text(variant.map { ModelChoice.effortLabel($0) } ?? "Default")
                .font(CandyFont.labelSmall)
                .foregroundStyle(on ? Palette.onPrimary : Palette.onBackground)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(on ? Palette.primary : Palette.containerHigh, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Effort \(variant.map { ModelChoice.effortLabel($0) } ?? "default")")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
