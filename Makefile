# Trice for Mac, built from source with SwiftPM and the Command Line Tools: no Xcode needed.
# MacPackage/ builds the Mac app from App/ and Mac/; Xcode builds the same app, and the iPhone and
# iPad app, from Trice.xcodeproj.
.PHONY: app install test check

# build/Trice.app: optimized, for this Mac, signed to run locally with Trice's bundle ID and
# sandbox (Scripts/package-app.sh).
app:
	Scripts/package-app.sh

# Builds the app, quits Trice if it is open, puts the new app in ~/Applications in place of the old
# one and opens it. The library stays in Trice's container (Scripts/install.sh).
install:
	Scripts/install.sh

# TriceCore's tests, and the Mac app's tests inside a sandboxed test host (Scripts/test.sh).
test:
	Scripts/test.sh

# What needs no build: the scripts, MacPackage's files against Xcode's, the SDK (Scripts/check.sh).
check:
	Scripts/check.sh
