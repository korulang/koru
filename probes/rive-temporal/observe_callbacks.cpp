// Keyed-callback oracle for the discrete-kind importer leg.
//
// reportKeyedCallbacks fires once per crossed callback key with the summed
// per-key elapsed deltas — the exact quantity KeyFrameCallback::apply
// reports through the keyed callback reporter. One input line per probe:
//
//   <fromSeconds> <toSeconds>
//
// prints "<count> <deltaSeconds>" for the (objectId, propertyKey) pair the
// generated fires/deltas tors reproduce. argv: asset board animation
// objectId propertyKey — objectId is the KeyedObject's stored target id,
// the same value reportKeyedCallback receives, so no Core* resolution is
// needed (nested artboard bodies stay undecoded without an instance).

#include <cstdint>
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>
#include <vector>

#include "rive/animation/keyed_callback_reporter.hpp"
#include "rive/animation/linear_animation.hpp"
#include "rive/artboard.hpp"
#include "rive/file.hpp"
#include "utils/no_op_factory.hpp"

class Reporter : public rive::KeyedCallbackReporter {
public:
  uint32_t objectId = 0;
  uint32_t propertyKey = 0;
  int count = 0;
  double deltaSum = 0;

  void reportKeyedCallback(uint32_t object, uint32_t property,
                           float elapsedSeconds) override {
    if (object != objectId || property != propertyKey) {
      return;
    }
    count++;
    deltaSum += elapsedSeconds;
  }
};

int main(int argc, char** argv) {
  if (argc != 6) {
    return 1;
  }
  std::ifstream input(argv[1], std::ios::binary);
  if (!input) {
    return 2;
  }
  std::vector<uint8_t> bytes(std::istreambuf_iterator<char>{input}, {});
  rive::NoOpFactory factory;
  auto file = rive::File::import(bytes, &factory);
  if (!file) {
    return 3;
  }
  auto board = file->artboardNamed(argv[2]);
  if (!board) {
    return 4;
  }
  auto animation = board->animation(argv[3]);
  if (!animation) {
    return 5;
  }
  Reporter reporter;
  reporter.objectId = (uint32_t)std::stoul(argv[4]);
  reporter.propertyKey = (uint32_t)std::stoul(argv[5]);

  std::string fromTok, toTok;
  while (std::cin >> fromTok >> toTok) {
    float from = std::stof(fromTok);
    float to = std::stof(toTok);
    reporter.count = 0;
    reporter.deltaSum = 0;
    animation->reportKeyedCallbacks(&reporter, from, to, 1.0f, false);
    std::cout << reporter.count << ' ' << reporter.deltaSum << '\n';
  }
  return std::cin.eof() ? 0 : 6;
}
