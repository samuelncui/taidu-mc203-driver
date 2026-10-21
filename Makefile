CXX := xcrun clang++
CXXFLAGS := -std=c++23 -O2 -Wall -Wextra -Werror
CLIENT_FLAGS := -I deps/karabiner/include -isystem deps/karabiner/vendor/vendor/include
FRAMEWORKS := -framework Foundation -framework IOKit -framework IOUSBHost
DEPENDENCY_REVISION := ac836ed8a974cd5182495251855cabdb762f50cb

.PHONY: all check check-deps test analyze clean
all: build/mc203se-receiver build/capture-reset-probe build/button-probe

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

build/mc203se-receiver: build/receiver.o build/backend.o
	$(CXX) $^ $(FRAMEWORKS) -o $@

build/capture-reset-probe: tools/capture_reset_probe.mm src/receiver_state.hpp Makefile | build
	$(CXX) $(CXXFLAGS) -fobjc-arc $< $(FRAMEWORKS) -o $@

build/button-probe: tools/button_probe.cpp Makefile | build
	$(CXX) $(CXXFLAGS) $< -framework CoreFoundation -framework IOKit -o $@

build/report-tests: tests/report_tests.cpp src/report.hpp Makefile | build
	$(CXX) $(CXXFLAGS) $< -o $@

build/backend-tests: tests/backend_tests.cpp src/virtual_mouse_backend.cpp src/virtual_mouse_backend.h src/report.hpp src/log.hpp Makefile | build check-deps
	$(CXX) $(CXXFLAGS) $(CLIENT_FLAGS) $< -framework Foundation -framework IOKit -o $@

build/receiver-tests: tests/receiver_state_tests.cpp src/receiver_state.hpp Makefile | build
	$(CXX) $(CXXFLAGS) $< -o $@

test: build/report-tests build/backend-tests build/receiver-tests
	./build/report-tests
	./build/backend-tests
	./build/receiver-tests
	python3 -B tests/packaging_tests.py

analyze: check-deps | build
	$(CXX) --analyze $(CXXFLAGS) -fobjc-arc src/receiver.mm -o build/receiver-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) $(CLIENT_FLAGS) src/virtual_mouse_backend.cpp -o build/backend-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) -fobjc-arc tools/capture_reset_probe.mm -o build/probe-analysis.plist
	$(CXX) --analyze $(CXXFLAGS) tools/button_probe.cpp -o build/button-probe-analysis.plist

check: all test analyze
	@for script in scripts/*.sh; do sh -n "$$script" || exit; done
	plutil -lint scripts/launchd/org.mc203se.adapter.plist scripts/launchd/org.mc203se.karabiner-daemon.plist

clean:
	rm -rf build

-include build/receiver.d build/backend.d
