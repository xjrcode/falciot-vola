all: app

# Release build wrapped as Vola.app
app:
	./build-app.sh

run: app
	./build/Vola.app/Contents/MacOS/Vola

# Self test: save/load, templating, request building, import, stored-secret compatibility, sending to a local echo
# server (tools/selftest.sh: 127.0.0.1 only, a free port, stopped on exit). Fails on any FAIL. Kept away from the
# person's own data: a temporary home (CFFIXED_USER_HOME), profile and data folder.
test:
	swift build
	tools/selftest.sh .build/debug/Vola

# The same without a server: the four checks that need one are reported as skipped, not failed.
test-offline:
	swift build
	tools/selftest.sh --offline .build/debug/Vola

.PHONY: all app run test test-offline
