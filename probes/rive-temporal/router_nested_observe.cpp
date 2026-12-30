// Observe the nested state machines in nested_vm_sync.riv without a renderer.
// Commands on stdin: a nonnegative millisecond count advances every machine
// once and prints one row; -2 fires the shared "go" trigger without advancing.
#include "rive/file.hpp"
#include "rive/artboard.hpp"
#include "rive/animation/state_machine_instance.hpp"
#include "rive/animation/nested_state_machine.hpp"
#include "rive/nested_artboard.hpp"
#include "rive/viewmodel/viewmodel_instance_boolean.hpp"
#include "rive/viewmodel/viewmodel_instance_trigger.hpp"
#include "utils/no_op_factory.hpp"
#include <fstream>
#include <iostream>
#include <iterator>
#include <vector>

using namespace rive;

static StateMachineInstance* childMachine(Artboard* board, const char* name) {
    for (auto nested : board->nestedArtboards()) {
        if (nested->name() != name) continue;
        for (auto animation : nested->nestedAnimations()) {
            if (animation->is<NestedStateMachine>()) {
                return animation->as<NestedStateMachine>()->stateMachineInstance();
            }
        }
    }
    return nullptr;
}

int main(int argc, char** argv) {
    if (argc != 2) return 1;
    std::ifstream input(argv[1], std::ios::binary);
    if (!input) return 2;
    std::vector<uint8_t> bytes(std::istreambuf_iterator<char>{input}, {});
    NoOpFactory factory;
    auto file = File::import(bytes, &factory);
    if (!file) return 3;
    auto instance = file->artboardNamed("Main");
    if (!instance) return 4;
    // CLI-built files carry a manifest watermark: while it plays,
    // advanceAndApply routes every frame's elapsed to the pre-roll, so
    // timed transitions can never finish mixing. The oracle compares
    // machine semantics, not the pre-roll, so it is released up front.
    instance->watermark(nullptr);
    auto board = instance->artboard();
    auto vm = file->createViewModelInstance(board->viewModelId(), 0);
    auto machine = instance->stateMachineAt(0);
    auto childA = childMachine(board, "ChildA");
    auto childB = childMachine(board, "ChildB");
    if (!vm || !machine || !childA || !childB) return 5;
    machine->bindViewModelInstance(vm);
    auto ready = vm->propertyValue("ready")->as<ViewModelInstanceBoolean>();
    auto go = vm->propertyValue("go")->as<ViewModelInstanceTrigger>();
    int tick = 0, ms;
    while (std::cin >> ms) {
        if (ms == -2) { go->trigger(); continue; }
        if (ms < 0) return 6;
        machine->advanceAndApply(ms / 1000.f);
        std::cout << tick++ << ' ' << machine->currentLayerAnimationName(0) << ' '
                  << childA->currentLayerAnimationName(0) << ' '
                  << childB->currentLayerAnimationName(0) << ' '
                  << int(ready->propertyValue()) << '\n';
    }
    return std::cin.eof() ? 0 : 7;
}
