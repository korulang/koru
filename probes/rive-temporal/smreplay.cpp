// smreplay — stdin-driven state-machine oracle for the vm-static slice.
//
// Script protocol (one command per line, # comments):
//   sm <artboardName>   bind artboard's SM[0] + its viewModelId() instance;
//                       advanceAndApply(0); prints "bound <name>"
//   adv <ms>            advanceAndApply(ms/1000); prints "pose=<n>|<names>"
//   vmset <prop> [v]    propertyValue(prop): trigger() when no v, else set by
//                       value type (bool/number/uint32-enum); prints "set <prop>"
//   vmget <prop>        prints "val=<prop>=<v>"
//   solos               prints "solos=<n>" and per-index "solo<i>=<acid>,<midx>"
//   solo <i>            prints "solo=<acid>,<midx>" for DFS-order solo i
//
// Pose = AnimationState animation name per layer, "|" joined — the same
// label router_dyn emits in -pose tors.
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <memory>
#include <sstream>
#include <string>
#include <vector>
#include "rive/file.hpp"
#include "utils/no_op_factory.hpp"
#include "rive/artboard.hpp"
#include "rive/component.hpp"
#include "rive/container_component.hpp"
#include "rive/solo.hpp"
#include "rive/nested_artboard.hpp"
#include "rive/animation/nested_state_machine.hpp"
#include "rive/data_bind/data_bind.hpp"
#include "rive/data_bind/data_bind_context.hpp"
#include "rive/viewmodel/viewmodel_instance_string.hpp"
#include "rive/animation/state_machine_instance.hpp"
#include "rive/animation/animation_state.hpp"
#include "rive/viewmodel/viewmodel_instance.hpp"
#include "rive/viewmodel/viewmodel_instance_trigger.hpp"
#include "rive/viewmodel/viewmodel_instance_boolean.hpp"
#include "rive/viewmodel/viewmodel_instance_number.hpp"
#include "rive/viewmodel/viewmodel_instance_enum.hpp"

using namespace rive;

struct SMScene {
    std::unique_ptr<ArtboardInstance> artboard;
    std::unique_ptr<StateMachineInstance> machine;
    rcp<ViewModelInstance> viewModel;
    std::vector<Solo*> solos;
};

static void collectSolos(Component* c, std::vector<Solo*>& out) {
    if (c == nullptr) return;
    if (c->is<Solo>()) { out.push_back(static_cast<Solo*>(c)); return; }
    if (c->is<ContainerComponent>()) {
        for (auto* child : static_cast<ContainerComponent*>(c)->children())
            collectSolos(child, out);
    }
}

static std::string poseOf(StateMachineInstance* sm) {
    std::string out;
    for (size_t li = 0; li < sm->layerCount(); li++) {
        if (li) out += "|";
        out += sm->currentLayerAnimationName(li);
    }
    return out;
}

static void treePoses(ArtboardInstance* ab, std::string& out) {
    for (auto* n : ab->nestedArtboards()) {
        auto* child = n->artboardInstance(0);
        for (auto* anim : n->nestedAnimations()) {
            auto* nsm = anim->is<NestedStateMachine>()
                ? anim->as<NestedStateMachine>() : nullptr;
            if (!nsm) continue;
            auto* smi = nsm->stateMachineInstance();
            if (!smi) continue;
            if (!out.empty()) out += " ";
            out += child ? child->name() : "?";
            out += ":" + poseOf(smi);
        }
        if (child) treePoses(child, out);
    }
}

static std::string vmValue(ViewModelInstanceValue* v) {
    if (v == nullptr) return "null";
    if (v->is<ViewModelInstanceTrigger>()) return "trig";
    if (auto* b = v->is<ViewModelInstanceBoolean>() ? static_cast<ViewModelInstanceBoolean*>(v) : nullptr) return b->propertyValue() ? "1" : "0";
    if (auto* n = v->is<ViewModelInstanceNumber>() ? static_cast<ViewModelInstanceNumber*>(v) : nullptr) {
        char buf[64]; snprintf(buf, sizeof buf, "%.9g", n->propertyValue()); return buf;
    }
    if (auto* e = v->is<ViewModelInstanceEnum>() ? static_cast<ViewModelInstanceEnum*>(v) : nullptr) {
        char buf[64]; snprintf(buf, sizeof buf, "%u", e->propertyValue()); return buf;
    }
    if (auto* st = v->is<ViewModelInstanceString>() ? static_cast<ViewModelInstanceString*>(v) : nullptr)
        return st->propertyValue();
    return "?";
}

int main(int argc, char** argv) {
    const char* path = argc > 1 ? argv[1] : "fixture.riv";
    FILE* f = fopen(path, "rb");
    if (!f) { fprintf(stderr, "open %s failed\n", path); return 1; }
    fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
    std::vector<uint8_t> bytes(sz);
    if (fread(bytes.data(), 1, sz, f) != (size_t)sz) { fclose(f); return 1; }
    fclose(f);
    NoOpFactory factory;
    auto file = File::import(bytes, &factory);
    if (!file) { fprintf(stderr, "import failed\n"); return 1; }

    std::vector<std::unique_ptr<SMScene>> scenes;
    SMScene* cur = nullptr;
    std::string line;
    while (std::getline(std::cin, line)) {
        if (line.empty() || line[0] == '#') continue;
        std::istringstream ss(line);
        std::string cmd; ss >> cmd;
        if (cmd == "sm") {
            std::string name; ss >> name;
            std::unique_ptr<ArtboardInstance> ab;
            bool numeric = !name.empty() && name.find_first_not_of("0123456789") == std::string::npos;
            if (numeric) ab = file->artboardAt((size_t)atoi(name.c_str()));
            else ab = file->artboardNamed(name);
            if (!ab) { printf("sm %s -> MISSING\n", name.c_str()); continue; }
            name = ab->name();
            auto smi = ab->stateMachineAt(0);
            if (!smi) { printf("sm %s -> NO_SM\n", name.c_str()); continue; }
            auto vm = file->createViewModelInstance(ab->viewModelId(), 0);
            smi->bindViewModelInstance(vm);
            smi->advanceAndApply(0.0f);
            auto scene = std::make_unique<SMScene>();
            scene->artboard = std::move(ab);
            scene->machine = std::move(smi);
            scene->viewModel = vm;
            collectSolos(scene->artboard.get(), scene->solos);
            printf("bound %s vm=%u solos=%zu\n", name.c_str(),
                   (unsigned)scene->artboard->viewModelId(), scene->solos.size());
            scenes.push_back(std::move(scene));
            cur = scenes.back().get();
        } else if (cur == nullptr) {
            printf("no-scene\n");
        } else if (cmd == "adv") {
            float ms; ss >> ms;
            cur->machine->advanceAndApply(ms / 1000.0f);
            printf("pose=%s\n", poseOf(cur->machine.get()).c_str());
            std::string tp; treePoses(cur->artboard.get(), tp);
            if (!tp.empty()) printf("tpose=%s\n", tp.c_str());
        } else if (cmd == "vmset") {
            std::string prop; ss >> prop;
            std::string val; ss >> val;
            auto* v = cur->viewModel->propertyValue(prop);
            if (v == nullptr) { printf("vmset %s -> NULL\n", prop.c_str()); continue; }
            if (val.empty()) {
                if (v->is<ViewModelInstanceTrigger>()) {
                    static_cast<ViewModelInstanceTrigger*>(v)->trigger();
                    printf("set %s fire\n", prop.c_str());
                } else printf("vmset %s -> NOTRIGGER\n", prop.c_str());
            } else if (auto* b = v->is<ViewModelInstanceBoolean>() ? static_cast<ViewModelInstanceBoolean*>(v) : nullptr) {
                b->propertyValue(val == "1" || val == "true");
                printf("set %s=%s\n", prop.c_str(), val.c_str());
            } else if (auto* n = v->is<ViewModelInstanceNumber>() ? static_cast<ViewModelInstanceNumber*>(v) : nullptr) {
                n->propertyValue((double)atof(val.c_str()));
                printf("set %s=%s\n", prop.c_str(), val.c_str());
            } else if (auto* e = v->is<ViewModelInstanceEnum>() ? static_cast<ViewModelInstanceEnum*>(v) : nullptr) {
                e->propertyValue((uint32_t)strtoul(val.c_str(), nullptr, 10));
                printf("set %s=%s\n", prop.c_str(), val.c_str());
            } else if (auto* st = v->is<ViewModelInstanceString>() ? static_cast<ViewModelInstanceString*>(v) : nullptr) {
                st->propertyValue(val);
                printf("set %s=%s\n", prop.c_str(), val.c_str());
            } else {
                printf("vmset %s -> TYPE?\n", prop.c_str());
            }
        } else if (cmd == "vmget") {
            std::string prop; ss >> prop;
            printf("val=%s=%s\n", prop.c_str(),
                   vmValue(cur->viewModel->propertyValue(prop)).c_str());
        } else if (cmd == "dbinds") {
            auto& binds = cur->artboard->dataBinds();
            printf("dbinds=%zu\n", binds.size());
            for (size_t i = 0; i < binds.size(); i++) {
                auto* b = binds[i];
                if (!b) { printf("bind%zu=null\n", i); continue; }
                auto* t = b->target();
                std::string tname = "null";
                if (t) {
                    if (auto* so = t->is<Solo>() ? static_cast<Solo*>(t) : nullptr) {
                        tname = "solo?";
                        for (size_t si = 0; si < cur->solos.size(); si++)
                            if (cur->solos[si] == so)
                                tname = "solo" + std::to_string(si);
                    } else if (t->is<Component>() &&
                               static_cast<Component*>(t)->name().length())
                        tname = static_cast<Component*>(t)->name();
                    else tname = "core";
                }
                printf("bind%zu key=%u flags=%u toSrc=%d tgt=%s", i,
                       b->propertyKey(), b->flags(), (int)b->isMainToSource(),
                       tname.c_str());
                if (b->is<DataBindContext>()) {
                    auto& ids = b->as<DataBindContext>()->sourcePathIds();
                    printf(" path=");
                    for (auto id : ids) printf("%u.", id);
                    if (b->converter()) printf(" conv=%d", (int)b->converter()->coreType());
                }
                printf("\n");
            }
        } else if (cmd == "solos") {
            printf("solos=%zu\n", cur->solos.size());
            for (size_t i = 0; i < cur->solos.size(); i++) {
                auto* s = cur->solos[i];
                printf("solo%zu=%u,%d kids=", i, (unsigned)s->activeComponentId(),
                       s->getActiveChildIndex());
                for (auto* ch : s->children())
                    printf("%u,", (unsigned)cur->artboard->idOf(ch));
                printf("\n");
            }
        } else if (cmd == "solo") {
            size_t i; ss >> i;
            if (i >= cur->solos.size()) { printf("solo %zu -> OOB\n", i); continue; }
            auto* s = cur->solos[i];
            printf("solo=%u,%d\n", (unsigned)s->activeComponentId(),
                   s->getActiveChildIndex());
        } else {
            printf("unknown %s\n", cmd.c_str());
        }
        fflush(stdout);
    }
    return 0;
}
