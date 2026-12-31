// Headless local-time oracle. Re-seed the property before each sample so a
// partial mix reads the supplied base even on repeated and backward seeks.
// Dispatch is per property key through the generated base classes — the same
// accessors KeyFrameDouble::apply reaches through CoreRegistry — so nodes,
// bones, vertices, trim paths, gradients and constraints share one path.
#include "rive/animation/linear_animation.hpp"
#include "rive/artboard.hpp"
#include "rive/file.hpp"
#include "rive/generated/animation/nested_linear_animation_base.hpp"
#include "rive/generated/animation/nested_number_base.hpp"
#include "rive/generated/animation/nested_remap_animation_base.hpp"
#include "rive/generated/bones/bone_base.hpp"
#include "rive/generated/bones/root_bone_base.hpp"
#include "rive/generated/constraints/follow_path_constraint_base.hpp"
#include "rive/generated/custom_property_color_base.hpp"
#include "rive/generated/joystick_base.hpp"
#include "rive/generated/layout_component_base.hpp"
#include "rive/generated/node_base.hpp"
#include "rive/generated/shapes/cubic_asymmetric_vertex_base.hpp"
#include "rive/generated/shapes/cubic_detached_vertex_base.hpp"
#include "rive/generated/shapes/cubic_mirrored_vertex_base.hpp"
#include "rive/generated/shapes/paint/feather_base.hpp"
#include "rive/generated/shapes/paint/gradient_stop_base.hpp"
#include "rive/generated/shapes/paint/linear_gradient_base.hpp"
#include "rive/generated/shapes/paint/solid_color_base.hpp"
#include "rive/generated/shapes/paint/stroke_base.hpp"
#include "rive/generated/shapes/paint/trim_path_base.hpp"
#include "rive/generated/shapes/straight_vertex_base.hpp"
#include "rive/generated/shapes/vertex_base.hpp"
#include "rive/generated/transform_component_base.hpp"
#include "rive/generated/viewmodel/viewmodel_instance_color_base.hpp"
#include "rive/generated/world_transform_component_base.hpp"
#include "utils/no_op_factory.hpp"
#include <fstream>
#include <iomanip>
#include <iostream>
#include <iterator>
#include <vector>

static float readProp(rive::Core* object, int key) {
    switch (key) {
            case 7: return object->as<rive::LayoutComponentBase>()->width();
            case 8: return object->as<rive::LayoutComponentBase>()->height();
            case 13: return object->as<rive::NodeBase>()->x();
            case 14: return object->as<rive::NodeBase>()->y();
            case 15: return object->as<rive::TransformComponentBase>()->rotation();
            case 16: return object->as<rive::TransformComponentBase>()->scaleX();
            case 17: return object->as<rive::TransformComponentBase>()->scaleY();
            case 18: return object->as<rive::WorldTransformComponentBase>()->opacity();
            case 24: return object->as<rive::VertexBase>()->x();
            case 25: return object->as<rive::VertexBase>()->y();
            case 26: return object->as<rive::StraightVertexBase>()->radius();
            case 33: return object->as<rive::LinearGradientBase>()->startY();
            case 34: return object->as<rive::LinearGradientBase>()->endX();
            case 35: return object->as<rive::LinearGradientBase>()->endY();
            case 39: return object->as<rive::GradientStopBase>()->position();
            case 42: return object->as<rive::LinearGradientBase>()->startX();
            case 46: return object->as<rive::LinearGradientBase>()->opacity();
            case 47: return object->as<rive::StrokeBase>()->thickness();
            case 79: return object->as<rive::CubicAsymmetricVertexBase>()->rotation();
            case 80: return object->as<rive::CubicAsymmetricVertexBase>()->inDistance();
            case 81: return object->as<rive::CubicAsymmetricVertexBase>()->outDistance();
            case 82: return object->as<rive::CubicMirroredVertexBase>()->rotation();
            case 83: return object->as<rive::CubicMirroredVertexBase>()->distance();
            case 84: return object->as<rive::CubicDetachedVertexBase>()->inRotation();
            case 85: return object->as<rive::CubicDetachedVertexBase>()->inDistance();
            case 86: return object->as<rive::CubicDetachedVertexBase>()->outRotation();
            case 87: return object->as<rive::CubicDetachedVertexBase>()->outDistance();
            case 89: return object->as<rive::BoneBase>()->length();
            case 90: return object->as<rive::RootBoneBase>()->x();
            case 91: return object->as<rive::RootBoneBase>()->y();
            case 114: return object->as<rive::TrimPathBase>()->start();
            case 115: return object->as<rive::TrimPathBase>()->end();
            case 116: return object->as<rive::TrimPathBase>()->offset();
            case 200: return object->as<rive::NestedLinearAnimationBase>()->mix();
            case 202: return object->as<rive::NestedRemapAnimationBase>()->time();
            case 239: return object->as<rive::NestedNumberBase>()->nestedValue();
            case 299: return object->as<rive::JoystickBase>()->x();
            case 300: return object->as<rive::JoystickBase>()->y();
            case 363: return object->as<rive::FollowPathConstraintBase>()->distance();
            case 706: return object->as<rive::LayoutComponentBase>()->fractionalWidth();
            case 749: return object->as<rive::FeatherBase>()->strength();
            case 750: return object->as<rive::FeatherBase>()->offsetX();
            case 751: return object->as<rive::FeatherBase>()->offsetY();
    }
    return 0;
}

// KeyFrameColor props carry packed ARGB (0xAARRGGBB). The base token arrives
// as a decimal uint32 so 32-bit values survive the text protocol intact.
static bool isColorKey(int key) {
    return key == 37 || key == 38 || key == 555 || key == 836;
}

static uint32_t readColor(rive::Core* object, int key) {
    switch (key) {
        case 37: return (uint32_t)object->as<rive::SolidColorBase>()->colorValue();
        case 38: return (uint32_t)object->as<rive::GradientStopBase>()->colorValue();
        case 555: return (uint32_t)object->as<rive::ViewModelInstanceColorBase>()->propertyValue();
        case 836: return (uint32_t)object->as<rive::CustomPropertyColorBase>()->propertyValue();
    }
    return 0;
}

static void writeColor(rive::Core* object, int key, uint32_t v) {
    switch (key) {
        case 37: object->as<rive::SolidColorBase>()->colorValue((int)v); return;
        case 38: object->as<rive::GradientStopBase>()->colorValue((int)v); return;
        case 555: object->as<rive::ViewModelInstanceColorBase>()->propertyValue((int)v); return;
        case 836: object->as<rive::CustomPropertyColorBase>()->propertyValue((int)v); return;
    }
}

static void writeProp(rive::Core* object, int key, float v) {
    switch (key) {
            case 7: object->as<rive::LayoutComponentBase>()->width(v); return;
            case 8: object->as<rive::LayoutComponentBase>()->height(v); return;
            case 13: object->as<rive::NodeBase>()->x(v); return;
            case 14: object->as<rive::NodeBase>()->y(v); return;
            case 15: object->as<rive::TransformComponentBase>()->rotation(v); return;
            case 16: object->as<rive::TransformComponentBase>()->scaleX(v); return;
            case 17: object->as<rive::TransformComponentBase>()->scaleY(v); return;
            case 18: object->as<rive::WorldTransformComponentBase>()->opacity(v); return;
            case 24: object->as<rive::VertexBase>()->x(v); return;
            case 25: object->as<rive::VertexBase>()->y(v); return;
            case 26: object->as<rive::StraightVertexBase>()->radius(v); return;
            case 33: object->as<rive::LinearGradientBase>()->startY(v); return;
            case 34: object->as<rive::LinearGradientBase>()->endX(v); return;
            case 35: object->as<rive::LinearGradientBase>()->endY(v); return;
            case 39: object->as<rive::GradientStopBase>()->position(v); return;
            case 42: object->as<rive::LinearGradientBase>()->startX(v); return;
            case 46: object->as<rive::LinearGradientBase>()->opacity(v); return;
            case 47: object->as<rive::StrokeBase>()->thickness(v); return;
            case 79: object->as<rive::CubicAsymmetricVertexBase>()->rotation(v); return;
            case 80: object->as<rive::CubicAsymmetricVertexBase>()->inDistance(v); return;
            case 81: object->as<rive::CubicAsymmetricVertexBase>()->outDistance(v); return;
            case 82: object->as<rive::CubicMirroredVertexBase>()->rotation(v); return;
            case 83: object->as<rive::CubicMirroredVertexBase>()->distance(v); return;
            case 84: object->as<rive::CubicDetachedVertexBase>()->inRotation(v); return;
            case 85: object->as<rive::CubicDetachedVertexBase>()->inDistance(v); return;
            case 86: object->as<rive::CubicDetachedVertexBase>()->outRotation(v); return;
            case 87: object->as<rive::CubicDetachedVertexBase>()->outDistance(v); return;
            case 89: object->as<rive::BoneBase>()->length(v); return;
            case 90: object->as<rive::RootBoneBase>()->x(v); return;
            case 91: object->as<rive::RootBoneBase>()->y(v); return;
            case 114: object->as<rive::TrimPathBase>()->start(v); return;
            case 115: object->as<rive::TrimPathBase>()->end(v); return;
            case 116: object->as<rive::TrimPathBase>()->offset(v); return;
            case 200: object->as<rive::NestedLinearAnimationBase>()->mix(v); return;
            case 202: object->as<rive::NestedRemapAnimationBase>()->time(v); return;
            case 239: object->as<rive::NestedNumberBase>()->nestedValue(v); return;
            case 299: object->as<rive::JoystickBase>()->x(v); return;
            case 300: object->as<rive::JoystickBase>()->y(v); return;
            case 363: object->as<rive::FollowPathConstraintBase>()->distance(v); return;
            case 706: object->as<rive::LayoutComponentBase>()->fractionalWidth(v); return;
            case 749: object->as<rive::FeatherBase>()->strength(v); return;
            case 750: object->as<rive::FeatherBase>()->offsetX(v); return;
            case 751: object->as<rive::FeatherBase>()->offsetY(v); return;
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
    int key;
    std::string msTok, baseTok, mixTok;
    while (std::cin >> key >> msTok >> baseTok >> mixTok) {
        float ms = std::stof(msTok);
        float mix = std::stof(mixTok);
        if (isColorKey(key)) {
            writeColor(object, key, (uint32_t)std::stoul(baseTok));
            animation->apply(board.get(), ms / 1000.f, mix);
            uint32_t v = readColor(object, key);
            // r g b a channel order matches the generated evaluators.
            std::cout << ((v >> 16) & 0xff) << ' ' << ((v >> 8) & 0xff) << ' '
                      << (v & 0xff) << ' ' << ((v >> 24) & 0xff) << '\n';
        } else {
            writeProp(object, key, std::stof(baseTok));
            animation->apply(board.get(), ms / 1000.f, mix);
            std::cout << std::setprecision(9) << readProp(object, key) << '\n';
        }
    }
    return std::cin.eof() ? 0 : 6;
}
