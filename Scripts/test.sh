#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
output=$(mktemp -d "${TMPDIR:-/tmp}/duopad-tests.XXXXXX")
trap 'rm -rf "$output"' EXIT

xcrun swiftc Shared/WireMessage.swift Phone/GestureEngine.swift Tests/GestureTests.swift -o "$output/gestures"
"$output/gestures"
xcrun swiftc Shared/WireMessage.swift Mac/MacInput.swift Mac/ShortcutCatalog.swift Tests/ReceiverTests.swift -o "$output/receiver"
"$output/receiver"
xcrun swiftc Shared/WireMessage.swift Shared/BluetoothAssist.swift Tests/AssistTests.swift -o "$output/assist"
"$output/assist"
xcrun swiftc Shared/*.swift Mac/BluetoothMotionReceiver.swift Mac/ReceiverServer.swift Phone/ConnectionRoute.swift Tests/TransportTests.swift -o "$output/transport"
"$output/transport"
xcrun swiftc Shared/WireMessage.swift Shared/BluetoothAssist.swift Shared/PeerChannel.swift Phone/ConnectionRoute.swift \
    Phone/BluetoothMotionPeripheral.swift Phone/PadConnection.swift Tests/ReconnectTests.swift -o "$output/reconnect"
"$output/reconnect" -directWiFiEnabled YES
