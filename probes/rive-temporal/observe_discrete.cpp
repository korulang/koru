// Headless local-time oracle for the non-interpolated keyframe kinds.
// Same protocol as observe_tracks.cpp — `key ms base mix` per sample — but
// dispatch is composite (coreType * 10000 + propertyKey) because hold kinds
// share property keys across unrelated target types. KeyFrameId/Uint/Bool/
// String apply() ignores mix and writes the keyed value whole; the observer
// re-seeds the base anyway so a mixed sample can never leak state.
#include "rive/animation/keyed_object.hpp"
#include "rive/animation/linear_animation.hpp"
#include "rive/artboard.hpp"
#include "rive/core/id.hpp"
#include "rive/file.hpp"
#include "rive/generated/animation/nested_bool_base.hpp"
#include "rive/generated/animation/nested_simple_animation_base.hpp"
#include "rive/generated/constraints/follow_path_constraint_base.hpp"
#include "rive/generated/constraints/scrolling/scroll_constraint_base.hpp"
#include "rive/generated/custom_property_boolean_base.hpp"
#include "rive/generated/custom_property_enum_base.hpp"
#include "rive/generated/custom_property_string_base.hpp"
#include "rive/generated/draw_rules_base.hpp"
#include "rive/generated/drawable_base.hpp"
#include "rive/generated/layout/grid_item_placement_base.hpp"
#include "rive/generated/layout/layout_component_style_base.hpp"
#include "rive/generated/layout/layout_sizing_style_base.hpp"
#include "rive/generated/layout_component_base.hpp"
#include "rive/generated/shapes/clipping_shape_base.hpp"
#include "rive/generated/shapes/paint/feather_base.hpp"
#include "rive/generated/solo_base.hpp"
#include "rive/generated/text/text_base.hpp"
#include "rive/generated/text/text_style_paint_base.hpp"
#include "rive/generated/text/text_value_run_base.hpp"
#include "rive/generated/viewmodel/viewmodel_instance_boolean_base.hpp"
#include "utils/no_op_factory.hpp"
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <vector>

static int composite(rive::Core* object, int key) {
    return (int)object->coreType() * 10000 + key;
}

static bool isId(uint32_t c) {
    switch (c) {
        case 147 * 10000 + 296:   // Solo::activeComponentId
        case 49 * 10000 + 121:  // DrawRules::drawTargetId
        case 135 * 10000 + 272: // TextValueRun::styleId
        case 616 * 10000 + 872: // CustomPropertyEnum::propertyValue
        case 137 * 10000 + 279: // TextStylePaint::fontAssetId
            return true;
    }
    return false;
}

static uint32_t readId(rive::Core* object, int key) {
    switch (composite(object, key)) {
        case 147 * 10000 + 296: return (uint32_t)object->as<rive::SoloBase>()->activeComponentId();
        case 49 * 10000 + 121: return (uint32_t)object->as<rive::DrawRulesBase>()->drawTargetId();
        case 135 * 10000 + 272: return (uint32_t)object->as<rive::TextValueRunBase>()->styleId();
        case 616 * 10000 + 872: return (uint32_t)object->as<rive::CustomPropertyEnumBase>()->propertyValue();
        case 137 * 10000 + 279: return (uint32_t)object->as<rive::TextStylePaintBase>()->fontAssetId();
    }
    return 0;
}

static void writeId(rive::Core* object, int key, uint32_t v) {
    switch (composite(object, key)) {
        case 147 * 10000 + 296: object->as<rive::SoloBase>()->activeComponentId(rive::Id(v)); return;
        case 49 * 10000 + 121: object->as<rive::DrawRulesBase>()->drawTargetId(rive::Id(v)); return;
        case 135 * 10000 + 272: object->as<rive::TextValueRunBase>()->styleId(rive::Id(v)); return;
        case 616 * 10000 + 872: object->as<rive::CustomPropertyEnumBase>()->propertyValue(rive::Id(v)); return;
        case 137 * 10000 + 279: object->as<rive::TextStylePaintBase>()->fontAssetId(rive::Id(v)); return;
    }
}

// Uint-typed props print through getUint semantics: the registry returns
// the raw stored integer (uint8/uint16 widen losslessly).
static bool isUint(uint32_t c) {
    switch (c) {
        case 420 * 10000 + 596:  // LayoutComponentStyle::displayValue
        case 420 * 10000 + 598:  // flexDirectionValue
        case 420 * 10000 + 599:  // directionValue
        case 420 * 10000 + 604:  // flexWrapValue
        case 420 * 10000 + 632:  // layoutAlignmentType
        case 420 * 10000 + 655:  // layoutWidthScaleType
        case 420 * 10000 + 656:  // layoutHeightScaleType
        case 1056 * 10000 + 655: // LayoutSizingStyle::layoutWidthScaleType
        case 1056 * 10000 + 656: // LayoutSizingStyle::layoutHeightScaleType
        case 1056 * 10000 + 596: // LayoutSizingStyle::displayValue
        case 134 * 10000 + 1027: // Text::verticalTrimTopValue
        case 134 * 10000 + 1028: // Text::verticalTrimBottomValue
        case 3 * 10000 + 450:    // Shape::additiveAmount (DrawableBase)
        case 1068 * 10000 + 1049:// GridItemPlacement::gridColumnSpan
        case 1068 * 10000 + 1050:// GridItemPlacement::gridRowSpan
        case 420 * 10000 + 606:  // intrinsicallySizedValue (bool-backed uint prop)
            return true;
    }
    return false;
}

static uint32_t readUint(rive::Core* object, int key) {
    switch (composite(object, key)) {
        case 420 * 10000 + 596: case 1056 * 10000 + 596:
            return object->as<rive::LayoutSizingStyleBase>()->displayValue();
        case 420 * 10000 + 598: return object->as<rive::LayoutComponentStyleBase>()->flexDirectionValue();
        case 420 * 10000 + 599: return object->as<rive::LayoutComponentStyleBase>()->directionValue();
        case 420 * 10000 + 604: return object->as<rive::LayoutComponentStyleBase>()->flexWrapValue();
        case 420 * 10000 + 632: return object->as<rive::LayoutComponentStyleBase>()->layoutAlignmentType();
        case 420 * 10000 + 655: case 1056 * 10000 + 655:
            return object->as<rive::LayoutSizingStyleBase>()->layoutWidthScaleType();
        case 420 * 10000 + 656: case 1056 * 10000 + 656:
            return object->as<rive::LayoutSizingStyleBase>()->layoutHeightScaleType();
        case 134 * 10000 + 1027: return object->as<rive::TextBase>()->verticalTrimTopValue();
        case 134 * 10000 + 1028: return object->as<rive::TextBase>()->verticalTrimBottomValue();
        case 3 * 10000 + 450: return object->as<rive::DrawableBase>()->additiveAmount();
        case 1068 * 10000 + 1049: return object->as<rive::GridItemPlacementBase>()->gridColumnSpan();
        case 1068 * 10000 + 1050: return object->as<rive::GridItemPlacementBase>()->gridRowSpan();
        case 420 * 10000 + 606: return object->as<rive::LayoutComponentStyleBase>()->intrinsicallySizedValue() ? 1 : 0;
    }
    return 0;
}

static void writeUint(rive::Core* object, int key, uint32_t v) {
    switch (composite(object, key)) {
        case 420 * 10000 + 596: case 1056 * 10000 + 596:
            object->as<rive::LayoutSizingStyleBase>()->displayValue((uint8_t)v); return;
        case 420 * 10000 + 598:
            object->as<rive::LayoutComponentStyleBase>()->flexDirectionValue((uint8_t)v); return;
        case 420 * 10000 + 599:
            object->as<rive::LayoutComponentStyleBase>()->directionValue((uint8_t)v); return;
        case 420 * 10000 + 604:
            object->as<rive::LayoutComponentStyleBase>()->flexWrapValue((uint8_t)v); return;
        case 420 * 10000 + 632:
            object->as<rive::LayoutComponentStyleBase>()->layoutAlignmentType((uint8_t)v); return;
        case 420 * 10000 + 655: case 1056 * 10000 + 655:
            object->as<rive::LayoutSizingStyleBase>()->layoutWidthScaleType((uint8_t)v); return;
        case 420 * 10000 + 656: case 1056 * 10000 + 656:
            object->as<rive::LayoutSizingStyleBase>()->layoutHeightScaleType((uint8_t)v); return;
        case 134 * 10000 + 1027:
            object->as<rive::TextBase>()->verticalTrimTopValue((uint8_t)v); return;
        case 134 * 10000 + 1028:
            object->as<rive::TextBase>()->verticalTrimBottomValue((uint8_t)v); return;
        case 3 * 10000 + 450:
            object->as<rive::DrawableBase>()->additiveAmount((uint8_t)v); return;
        case 1068 * 10000 + 1049:
            object->as<rive::GridItemPlacementBase>()->gridColumnSpan((uint16_t)v); return;
        case 1068 * 10000 + 1050:
            object->as<rive::GridItemPlacementBase>()->gridRowSpan((uint16_t)v); return;
        case 420 * 10000 + 606:
            object->as<rive::LayoutComponentStyleBase>()->intrinsicallySizedValue(v != 0); return;
    }
}

static bool isBool(uint32_t c) {
    switch (c) {
        case 96 * 10000 + 201:   // NestedSimpleAnimation::isPlaying
        case 123 * 10000 + 238:  // NestedBool::nestedValue
        case 533 * 10000 + 752:  // Feather::inner
        case 42 * 10000 + 94:    // ClippingShape::isVisible
        case 92 * 10000 + 895:   // NestedArtboard::isPaused
        case 452 * 10000 + 895:  // NestedArtboardLayout::isPaused
        case 409 * 10000 + 196:  // LayoutComponent::clip
        case 129 * 10000 + 245:  // CustomPropertyBoolean::propertyValue
        case 449 * 10000 + 593:  // ViewModelInstanceBoolean::propertyValue
        case 521 * 10000 + 891:  // ScrollConstraint::interactive
        case 165 * 10000 + 364:  // FollowPathConstraint::orient
            return true;
    }
    return false;
}

static bool readBool(rive::Core* object, int key) {
    switch (composite(object, key)) {
        case 96 * 10000 + 201: return object->as<rive::NestedSimpleAnimationBase>()->isPlaying();
        case 123 * 10000 + 238: return object->as<rive::NestedBoolBase>()->nestedValue();
        case 533 * 10000 + 752: return object->as<rive::FeatherBase>()->inner();
        case 42 * 10000 + 94: return object->as<rive::ClippingShapeBase>()->isVisible();
        case 92 * 10000 + 895: case 452 * 10000 + 895:
            return object->as<rive::NestedArtboardBase>()->isPaused();
        case 409 * 10000 + 196: return object->as<rive::LayoutComponentBase>()->clip();
        case 129 * 10000 + 245: return object->as<rive::CustomPropertyBooleanBase>()->propertyValue();
        case 449 * 10000 + 593: return object->as<rive::ViewModelInstanceBooleanBase>()->propertyValue();
        case 521 * 10000 + 891: return object->as<rive::ScrollConstraintBase>()->interactive();
        case 165 * 10000 + 364: return object->as<rive::FollowPathConstraintBase>()->orient();
    }
    return false;
}

static void writeBool(rive::Core* object, int key, bool v) {
    switch (composite(object, key)) {
        case 96 * 10000 + 201: object->as<rive::NestedSimpleAnimationBase>()->isPlaying(v); return;
        case 123 * 10000 + 238: object->as<rive::NestedBoolBase>()->nestedValue(v); return;
        case 533 * 10000 + 752: object->as<rive::FeatherBase>()->inner(v); return;
        case 42 * 10000 + 94: object->as<rive::ClippingShapeBase>()->isVisible(v); return;
        case 92 * 10000 + 895: case 452 * 10000 + 895:
            object->as<rive::NestedArtboardBase>()->isPaused(v); return;
        case 409 * 10000 + 196: object->as<rive::LayoutComponentBase>()->clip(v); return;
        case 129 * 10000 + 245: object->as<rive::CustomPropertyBooleanBase>()->propertyValue(v); return;
        case 449 * 10000 + 593: object->as<rive::ViewModelInstanceBooleanBase>()->propertyValue(v); return;
        case 521 * 10000 + 891: object->as<rive::ScrollConstraintBase>()->interactive(v); return;
        case 165 * 10000 + 364: object->as<rive::FollowPathConstraintBase>()->orient(v); return;
    }
}

static bool isString(uint32_t c) {
    return c == 130 * 10000 + 246 || c == 135 * 10000 + 268;
}

static const std::string& readString(rive::Core* object, int key) {
    static const std::string empty;
    switch (composite(object, key)) {
        case 130 * 10000 + 246: return object->as<rive::CustomPropertyStringBase>()->propertyValue();
        case 135 * 10000 + 268: return object->as<rive::TextValueRunBase>()->text();
    }
    return empty;
}

static void writeString(rive::Core* object, int key, const std::string& v) {
    switch (composite(object, key)) {
        case 130 * 10000 + 246: object->as<rive::CustomPropertyStringBase>()->propertyValue(v); return;
        case 135 * 10000 + 268: object->as<rive::TextValueRunBase>()->text(v); return;
    }
}

int main(int argc, char** argv) {
    if (argc != 5) return 1;
    std::ifstream input(argv[1], std::ios::binary);
    if (!input) return 2;
    std::vector<uint8_t> bytes(std::istreambuf_iterator<char>{input}, {});
    rive::NoOpFactory factory;
    auto file = rive::File::import(bytes, &factory);
    if (!file) return 3;
    auto board = file->artboardNamed(argv[2]);
    if (!board) return 4;
    auto animation = board->animation(argv[3]);
    auto object = board->rive::Artboard::resolve(std::stoul(argv[4]));
    if (!animation) { std::cerr << "unknown animation " << argv[3]; return 5; }
    if (!object) {
        std::cerr << "invalid target " << argv[4];
        return 5;
    }
    // Apply only the KeyedObject driving this slot; siblings can write
    // props whose setters need a layout context headless import lacks.
    const unsigned long targetId = std::stoul(argv[4]);
    const rive::KeyedObject* keyed = nullptr;
    for (size_t i = 0; i < animation->numKeyedObjects(); ++i) {
        const auto* candidate = animation->getObject(i);
        if (candidate != nullptr && candidate->objectId() == targetId) {
            keyed = candidate;
            break;
        }
    }
    if (keyed == nullptr) {
        std::cerr << "no keyed object for slot " << argv[4];
        return 5;
    }
    auto applyAt = [&](float seconds, float mix) {
        const_cast<rive::KeyedObject*>(keyed)->apply(board.get(), seconds, mix);
    };
    int key;
    std::string msTok, baseTok, mixTok;
    while (std::cin >> key >> msTok >> baseTok >> mixTok) {
        float ms = std::stof(msTok);
        float mix = std::stof(mixTok);
        uint32_t c = (uint32_t)object->coreType() * 10000 + (uint32_t)key;
        if (isString(c)) {
            writeString(object, key, baseTok);
            applyAt(ms / 1000.f, mix);
            std::cout << readString(object, key) << '\n';
        } else if (isId(c)) {
            writeId(object, key, (uint32_t)std::stoul(baseTok));
            applyAt(ms / 1000.f, mix);
            std::cout << readId(object, key) << '\n';
        } else if (isUint(c)) {
            writeUint(object, key, (uint32_t)std::stoul(baseTok));
            applyAt(ms / 1000.f, mix);
            std::cout << readUint(object, key) << '\n';
        } else if (isBool(c)) {
            writeBool(object, key, std::stof(baseTok) != 0.0f);
            applyAt(ms / 1000.f, mix);
            std::cout << (readBool(object, key) ? 1 : 0) << '\n';
        } else {
            std::cerr << "unsupported discrete key " << key
                      << " on coreType " << object->coreType() << '\n';
            return 6;
        }
    }
    return std::cin.eof() ? 0 : 7;
}
