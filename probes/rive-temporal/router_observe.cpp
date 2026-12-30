// Read the live property after the state machine has applied both poses.
#include "rive/animation/state_machine_instance.hpp"
#include "rive/artboard.hpp"
#include "rive/file.hpp"
#include "rive/node.hpp"
#include "rive/viewmodel/viewmodel_instance_boolean.hpp"
#include "rive/viewmodel/viewmodel_instance_trigger.hpp"
#include "utils/no_op_factory.hpp"
#include <fstream>
#include <iomanip>
#include <iostream>
#include <iterator>
#include <vector>

int main(int argc, char** argv) {
    if (argc != 2) return 1;
    std::ifstream input(argv[1], std::ios::binary);
    if (!input) return 2;
    std::vector<uint8_t> bytes(std::istreambuf_iterator<char>{input}, {});
    rive::NoOpFactory factory;
    auto file = rive::File::import(bytes, &factory);
    if (!file) return 3;
    auto board = file->artboardNamed("TransitionEnd");
    if (!board) return 4;
    // Release any manifest watermark pre-roll: while it plays every frame's
    // elapsed goes to the watermark, so timed transitions never finish.
    board->watermark(nullptr);
    auto vm = file->createViewModelInstance(board->viewModelId(), 0);
    auto machine = board->stateMachineAt(0);
    auto object = board->rive::Artboard::resolve(1);
    if (!vm || !machine || !object || !object->is<rive::Node>()) return 5;
    machine->bindViewModelInstance(vm);
    auto node = object->as<rive::Node>();
    auto ready = vm->propertyValue("ready")->as<rive::ViewModelInstanceBoolean>();
    auto go = vm->propertyValue("go")->as<rive::ViewModelInstanceTrigger>();
    int ms;
    while (std::cin >> ms) {
        if (ms == -2) { go->trigger(); continue; }
        if (ms < 0) return 6;
        machine->advanceAndApply(ms / 1000.f);
        std::cout << machine->currentLayerAnimationName(0) << ' '
                  << ready->propertyValue() << ' ' << std::setprecision(9)
                  << node->x() << '\n';
    }
    return std::cin.eof() ? 0 : 7;
}
