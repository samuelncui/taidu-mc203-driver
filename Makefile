CXX := xcrun clang++
CXXFLAGS := -std=c++17 -fobjc-arc -Wall -Wextra -Werror
FRAMEWORKS := -framework Foundation -framework IOKit -framework IOUSBHost

.PHONY: all check clean
all: build/capture-reset-probe

build:
	mkdir -p build

build/capture-reset-probe: tools/capture_reset_probe.mm | build
	$(CXX) $(CXXFLAGS) $< $(FRAMEWORKS) -o $@

check: all
	$(CXX) --analyze $(CXXFLAGS) tools/capture_reset_probe.mm -o build/static-analysis.plist

clean:
	rm -rf build
