//
//  Model.swift
//  Gaia
//
//  Created by GAIA Framework on 5/27/24.
//

import GaiaSDK
import Foundation

enum NativeImageToolPolicy {
    static func guidance(for tools: [String], assistantBound: Bool) -> String {
        let canEdit = tools.contains("edit_image")
        if tools.contains("layerize_image") {
            return canEdit
                ? "Describe an edit or ask to separate layers. Preparing layers requires approval."
                : "Ask to separate one image into layers. You’ll approve before processing."
        }
        if assistantBound {
            return canEdit
                ? "Image Editing is enabled for this assistant. Approval may be required."
                : "Image Editing must be enabled in this assistant’s configuration."
        }
        return canEdit
            ? "Image Editing is on. Describe your changes. Approval may be required."
            : "Image Editing is off. Enable edit_image in Settings → Tools."
    }

    static func functions(_ selected: [String], model: Model?, editingEnabled: Bool, discoveryFailed: Bool,
                          assistantBound: Bool = false) -> [String] {
        guard !assistantBound, model?.supportsConversationalImageEditing != true else { return [] }
        var seen = Set<String>()
        let canEdit = model?.supportsTools == true && editingEnabled && !discoveryFailed
        return selected.filter { name in
            guard seen.insert(name).inserted else { return false }
            return (name != "edit_image" && name != "layerize_image") || canEdit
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
