# Uses full Xcode when it is ready, otherwise Apple's Command Line Tools.
if ! xcodebuild -version >/dev/null 2>&1 || ! xcrun swift --version >/dev/null 2>&1; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
