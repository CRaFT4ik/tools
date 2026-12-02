APP := build/Mac Unsleep.app
SIGN_IDENTITY ?= -

.PHONY: all app test smoke clean
all: app

app:
	@test "$$(uname -s)" = Darwin || { printf '%s\n' 'The app requires macOS and Xcode Command Line Tools.'; exit 1; }
	mkdir -p "$(APP)/Contents/MacOS"
	cp Info.plist "$(APP)/Contents/Info.plist"
	xcrun clang++ -std=c++17 -O2 -Wall -Wextra -Wno-unused-parameter -fobjc-arc -mmacosx-version-min=13.0 \
		-framework AppKit -framework CoreGraphics -framework IOKit -framework ServiceManagement \
		src/main.mm -o "$(APP)/Contents/MacOS/mac-unsleep"
	codesign --force --sign "$(SIGN_IDENTITY)" "$(APP)"
	codesign --verify --strict "$(APP)"

test:
	mkdir -p build
	$(CXX) -std=c++17 -Wall -Wextra -Werror -pedantic -Isrc tests/schedule.cpp -o build/schedule-test
	./build/schedule-test

smoke: test app
	/bin/sh tests/smoke-macos.sh "$(APP)/Contents/MacOS/mac-unsleep"

clean:
	rm -rf build
