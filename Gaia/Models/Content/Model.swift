//
//  Model.swift
//  Gaia
//
//  Created by GAIA Framework on 5/27/24.
//

import GaiaSDK
import Foundation

enum NativeImageToolPolicy {
    static func functions(_ selected: [String], model: Model?, editingEnabled: Bool, discoveryFailed: Bool,
                          assistantBound: Bool = false) -> [String] {
        guard !assistantBound, model?.supportsConversationalImageEditing != true else { return [] }
        var seen = Set<String>()
        return selected.filter {
            seen.insert($0).inserted && ($0 != "edit_image" || (model?.supportsTools == true && editingEnabled && !discoveryFailed))
        }
    }
}

struct PaintedStroke: Equatable {
    var points: [CGPoint]  // Normalized, relative to the upright source.
    let diameter: CGFloat // Fraction of the shorter edge.
    let erases: Bool
}

struct PaintedImageDraft {
    var selection: ImageEditSelection
    let strokes: [PaintedStroke]
}

struct IdentifiableModel: Identifiable {
    let id: String
    let model: Model
    
    init(model: Model) {
        self.id = model.id
        self.model = model
    }
}
