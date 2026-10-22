export MACOSX_DEPLOYMENT_TARGET := 13.0
.DELETE_ON_ERROR:

# CI can build offline with ad-hoc signing. Installation requires the stable
# certificate configured by scripts/setup-signing.py; never fall back on failure.
SIGNING_IDENTITY ?= -
SIGNING_KEYCHAIN ?=
-include .local-signing.mk

CXX := xcrun clang++
CC := xcrun clang
CXXFLAGS := -std=c++23 -O2 -Wall -Wextra -Werror
CLIENT_FLAGS := -I deps/karabiner/include -isystem deps/karabiner/vendor/vendor/include
FRAMEWORKS := -framework Foundation -framework IOKit -framework IOUSBHost -framework SystemConfiguration
SESSION_FRAMEWORKS := -framework AppKit -framework ApplicationServices -framework Carbon -framework CoreVideo -framework IOKit
YAML_FLAGS := -I deps/libyaml/include -DYAML_DECLARE_STATIC -DYAML_VERSION_MAJOR=0 -DYAML_VERSION_MINOR=2 -DYAML_VERSION_PATCH=5 -DYAML_VERSION_STRING='"0.2.5"'
YAML_OBJECTS := build/yaml-api.o build/yaml-reader.o build/yaml-scanner.o build/yaml-parser.o
INPUT_OBJECTS := build/input_config.o build/local_channel.o $(YAML_OBJECTS)
DEPENDENCY_REVISION := ac836ed8a974cd5182495251855cabdb762f50cb

.PHONY: all check check-deps test benchmark analyze clean FORCE
all: build/mc203se-receiver build/MC203SE.app/Contents/MacOS/mc203se build/button-probe
FORCE:

build:
	mkdir -p build

check-deps:
	@test "$$(git -C deps/karabiner rev-parse HEAD)" = "$(DEPENDENCY_REVISION)" || \
	  { echo "Run git submodule update --init --recursive for the pinned client."; exit 1; }
	@git -C deps/karabiner diff --quiet HEAD -- include vendor/vendor/include || \
	  { echo "Dependency headers have local changes; restore the pinned revision."; exit 1; }

build/receiver.o: src/receiver.mm src/receiver_state.hpp src/virtual_mouse_backend.h src/log.hpp Makefile | build
	$(CXX) $(CXXFLAGS) -fobjc-arc -MMD -MP -c $< -o $@

build/backend.o: src/virtual_mouse_backend.cpp src/virtual_mouse_backend.h src/report.hpp src/log.hpp Makefile | build check-deps
	$(CXX) $(CXXFLAGS) $(CLIENT_FLAGS) -MMD -MP -c $< -o $@

build/mc203se-receiver: build/receiver.o build/backend.o build/input_service.o $(INPUT_OBJECTS)
	$(CXX) $^ $(FRAMEWORKS) -o $@

build/yaml-%.o: deps/libyaml/src/%.c deps/libyaml/src/yaml_private.h deps/libyaml/include/yaml.h Makefile | build
	$(CC) -std=c11 -O2 $(YAML_FLAGS) -MMD -MP -c $< -o $@

build/%.o: src/%.cpp Makefile | build
	$(CXX) $(CXXFLAGS) -I deps/libyaml/include -MMD -MP -c $< -o $@

build/%.o: src/%.mm Makefile | build
	$(CXX) $(CXXFLAGS) -fobjc-arc -MMD -MP -c $< -o $@

build/mc203se: build/session_main.o build/pointer_input.o build/button_engine.o build/mac_effects.o build/scroll_engine.o build/input_config.o build/local_channel.o $(YAML_OBJECTS)
	$(CXX) $^ $(SESSION_FRAMEWORKS) -o $@

build/MC203SE.app/Contents/MacOS/mc203se: build/mc203se scripts/app/Info.plist scripts/sign-app.sh FORCE
	mkdir -p build/MC203SE.app/Contents/MacOS
	cp build/mc203se $@
	cp scripts/app/Info.plist build/MC203SE.app/Contents/Info.plist
	sh scripts/sign-app.sh build/MC203SE.app "$(SIGNING_IDENTITY)" "$(SIGNING_KEYCHAIN)" || { rm -f "$@"; exit 1; }

build/button-probe: tools/button_probe.cpp Makefile | build
	$(CXX) $(CXXFLAGS) $< -framework CoreFoundation -framework IOKit -o $@

build/live-action-probe: tools/live_action_probe.mm build/mac_effects.o build/scroll_engine.o build/input_config.o $(YAML_OBJECTS)
	$(CXX) $(CXXFLAGS) -fobjc-arc $^ $(SESSION_FRAMEWORKS) -o $@

build/permission-cost-probe: tools/permission_cost_probe.mm Makefile | build
	$(CXX) $(CXXFLAGS) $< -framework ApplicationServices -o $@

build/pointer-probe: tools/pointer_probe.mm src/pointer_source.hpp Makefile | build
	$(CXX) $(CXXFLAGS) -fobjc-arc $< -framework Foundation -framework ApplicationServices -framework IOKit -o $@

build/gesture-trace: tools/gesture_trace.mm Makefile | build
	$(CXX) $(CXXFLAGS) -fobjc-arc $< -framework Foundation -framework ApplicationServices -framework IOKit -o $@

build/hid-stream-probe: tools/hid_stream_probe.mm Makefile | build
	$(CXX) $(CXXFLAGS) -fobjc-arc $< -framework Foundation -framework IOKit -o $@

build/report-tests: tests/report_tests.cpp src/report.hpp Makefile | build
	$(CXX) $(CXXFLAGS) $< -o $@

build/backend-tests: tests/backend_tests.cpp src/virtual_mouse_backend.cpp src/virtual_mouse_backend.h src/report.hpp src/log.hpp Makefile | build check-deps
	$(CXX) $(CXXFLAGS) $(CLIENT_FLAGS) $< -framework Foundation -framework IOKit -o $@

build/receiver-tests: tests/receiver_state_tests.cpp src/receiver_state.hpp Makefile | build
	$(CXX) $(CXXFLAGS) $< -o $@

build/receiver-startup-tests: tests/receiver_startup_tests.mm src/receiver.mm src/receiver_state.hpp src/virtual_mouse_backend.h build/input_service.o $(INPUT_OBJECTS)
	$(CXX) $(CXXFLAGS) -fobjc-arc tests/receiver_startup_tests.mm build/input_service.o $(INPUT_OBJECTS) $(FRAMEWORKS) -o $@

build/input-config-tests: tests/input_config_tests.cpp build/input_config.o build/button_engine.o $(YAML_OBJECTS)
	$(CXX) $(CXXFLAGS) $^ -o $@

build/button-engine-tests: tests/button_engine_tests.cpp build/button_engine.o
	$(CXX) $(CXXFLAGS) $^ -o $@

build/pointer-source-tests: tests/pointer_source_tests.cpp src/pointer_source.hpp Makefile | build
	$(CXX) $(CXXFLAGS) $< -o $@

build/target-report-tests: tests/target_report_tests.cpp src/target_report.hpp Makefile | build
	$(CXX) $(CXXFLAGS) $< -o $@

build/scroll-engine-tests: tests/scroll_engine_tests.cpp build/scroll_engine.o
	$(CXX) $(CXXFLAGS) $^ -o $@

build/local-channel-tests: tests/local_channel_tests.cpp build/local_channel.o
	$(CXX) $(CXXFLAGS) $^ -o $@

build/input-service-tests: tests/input_service_tests.mm build/input_service.o $(INPUT_OBJECTS)
	$(CXX) $(CXXFLAGS) -fobjc-arc $^ -framework Foundation -framework SystemConfiguration -o $@

build/mac-effects-readonly-tests: tests/mac_effects_readonly_tests.mm build/mac_effects.o build/scroll_engine.o
	$(CXX) $(CXXFLAGS) -fobjc-arc $^ $(SESSION_FRAMEWORKS) -o $@

build/mac-effects-event-tests: tests/mac_effects_event_tests.mm build/mac_effects.o build/scroll_engine.o
	$(CXX) $(CXXFLAGS) -fobjc-arc -Wl,-export_dynamic $^ $(SESSION_FRAMEWORKS) -o $@

build/pointer-input-tests: tests/pointer_input_tests.mm build/pointer_input.o build/button_engine.o
	$(CXX) $(CXXFLAGS) -fobjc-arc -Wl,-export_dynamic $^ $(SESSION_FRAMEWORKS) -o $@

build/session-runtime-tests: tests/session_runtime_tests.mm src/session_main.mm src/mac_effects.hpp build/scroll_engine.o build/input_config.o build/local_channel.o $(YAML_OBJECTS)
	$(CXX) $(CXXFLAGS) -fobjc-arc $< build/scroll_engine.o build/input_config.o build/local_channel.o $(YAML_OBJECTS) $(SESSION_FRAMEWORKS) -o $@

build/input-path-benchmark: tests/input_path_benchmark.mm build/input_service.o $(INPUT_OBJECTS)
	$(CXX) $(CXXFLAGS) -fobjc-arc $^ -framework Foundation -framework SystemConfiguration -o $@

benchmark: build/input-path-benchmark
	./build/input-path-benchmark

test: build/pointer-input-tests build/report-tests build/backend-tests build/receiver-tests build/receiver-startup-tests build/input-config-tests build/button-engine-tests build/pointer-source-tests build/target-report-tests build/scroll-engine-tests build/local-channel-tests build/input-service-tests build/mac-effects-readonly-tests build/mac-effects-event-tests build/session-runtime-tests build/mc203se
	./build/report-tests
	./build/backend-tests
	./build/receiver-tests
	./build/receiver-startup-tests
	./build/input-config-tests
	./build/button-engine-tests
	./build/pointer-source-tests
	./build/target-report-tests
	./build/scroll-engine-tests
	./build/local-channel-tests
	./build/input-service-tests
	./build/pointer-input-tests
	./build/mac-effects-readonly-tests
	./build/mac-effects-event-tests
	./build/session-runtime-tests
	python3 -B tests/session_cli_tests.py
	python3 -B tests/packaging_tests.py
	python3 -B tests/signing_policy_tests.py
	python3 -B tests/signing_setup_tests.py

analyze: check-deps | build
	$(CXX) --analyze $(CXXFLAGS) -fobjc-arc src/receiver.mm -o build/receiver-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) $(CLIENT_FLAGS) src/virtual_mouse_backend.cpp -o build/backend-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) tools/button_probe.cpp -o build/button-probe-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) -fobjc-arc src/input_service.mm -o build/input-service-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) -fobjc-arc src/pointer_input.mm -o build/pointer-input-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) -fobjc-arc src/session_main.mm -o build/session-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) -fobjc-arc src/mac_effects.mm -o build/mac-effects-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) -I deps/libyaml/include src/input_config.cpp -o build/config-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) src/button_engine.cpp -o build/button-engine-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) src/scroll_engine.cpp -o build/scroll-engine-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) src/local_channel.cpp -o build/local-channel-analysis.plist

check: all test analyze
	@for script in scripts/*.sh; do sh -n "$$script" || exit; done
	plutil -lint scripts/launchd/org.mc203se.adapter.plist scripts/launchd/org.mc203se.karabiner-daemon.plist scripts/launchd/org.mc203se.input.plist scripts/app/Info.plist

clean:
	rm -rf build

-include $(wildcard build/*.d)
