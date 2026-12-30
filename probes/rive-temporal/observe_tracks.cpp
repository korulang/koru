// Headless local-time oracle. Re-seed the property before each sample so a
// partial mix reads the supplied base even on repeated and backward seeks.
#include "rive/animation/linear_animation.hpp"
#include "rive/artboard.hpp"
#include "rive/file.hpp"
#include "rive/node.hpp"
#include "utils/no_op_factory.hpp"
#include <fstream>
#include <iomanip>
#include <iostream>
#include <iterator>
#include <vector>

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
    if (!object || !object->is<rive::Node>()) {
        std::cerr << "invalid target " << argv[4] << " type " << (object ? object->coreType() : -1);
        return 5;
    }
    auto node = object->as<rive::Node>();
    int key;
    float ms, base, mix;
    while (std::cin >> key >> ms >> base >> mix) {
        switch (key) {
            case 13: node->x(base); break;
            case 14: node->y(base); break;
            case 15: node->rotation(base); break;
            case 16: node->scaleX(base); break;
            case 17: node->scaleY(base); break;
            case 18: node->opacity(base); break;
            default: return 7;
        }
        animation->apply(board.get(), ms / 1000.f, mix);
        const float values[] = {node->x(), node->y(), node->rotation(),
                                node->scaleX(), node->scaleY(), node->opacity()};
        std::cout << std::setprecision(9) << values[key - 13] << '\n';
    }
    return std::cin.eof() ? 0 : 6;
}
