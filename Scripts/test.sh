#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
output=$(mktemp -d "${TMPDIR:-/tmp}/iphone-duo-macbook-controller-tests.XXXXXX")
trap 'rm -rf "$output"' EXIT

if [ "${1:-}" = "--keyboard" ]; then
    # Pass a booted iOS simulator's UDID when more than one simulator is running.
    xcrun --sdk iphonesimulator swiftc -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
        -target "$(uname -m)-apple-ios27.1-simulator" \
        Shared/WireMessage.swift Phone/RemoteKeyboard.swift Tests/RemoteKeyboardTests.swift -o "$output/keyboard"
    xcrun simctl spawn "${2:-booted}" "$output/keyboard"
    exit
fi

if [ "${1:-}" = "--window-capture" ]; then
    xcrun swiftc Shared/Pairing.swift Shared/CanvasVideo.swift Shared/WireMessage.swift Mac/CanvasEncoder.swift \
        Mac/WindowCanvas.swift Mac/MacInput.swift Phone/CanvasDecoder.swift Tests/WindowCanvasIntegration.swift -o "$output/window-capture"
    "$output/window-capture"
    exit
fi

xcrun swiftc Shared/WireMessage.swift Phone/GestureEngine.swift Phone/CanvasViewport.swift Tests/GestureTests.swift -o "$output/gestures"
"$output/gestures"
xcrun swiftc Shared/WireMessage.swift Phone/ThumbWheelMotion.swift Tests/ThumbWheelTests.swift -o "$output/thumbwheel"
"$output/thumbwheel"
xcrun swiftc Shared/WireMessage.swift Mac/NowPlayingObserver.swift Tests/NowPlayingObserverTests.swift -o "$output/nowplaying"
"$output/nowplaying"
xcrun swiftc Shared/WireMessage.swift Mac/MacInput.swift Mac/ShortcutCatalog.swift Tests/ReceiverTests.swift -o "$output/receiver"
"$output/receiver"
xcrun swiftc Shared/WireMessage.swift Shared/BluetoothAssist.swift Tests/AssistTests.swift -o "$output/assist"
"$output/assist"
xcrun swiftc Shared/*.swift Mac/BluetoothMotionReceiver.swift Mac/ReceiverServer.swift Phone/ConnectionRoute.swift Tests/TransportTests.swift -o "$output/transport"
"$output/transport"
xcrun swiftc Shared/WireMessage.swift Shared/BluetoothAssist.swift Shared/PeerChannel.swift Shared/CanvasVideo.swift Phone/ConnectionRoute.swift \
    Phone/BluetoothMotionPeripheral.swift Phone/PadConnection.swift Tests/ReconnectTests.swift -o "$output/reconnect"
"$output/reconnect" -directWiFiEnabled YES

xcrun swiftc Shared/Pairing.swift Shared/WireMessage.swift Shared/PeerChannel.swift Shared/CanvasVideo.swift Tests/CanvasVideoTests.swift -o "$output/canvasvideo"
"$output/canvasvideo"
xcrun swiftc Shared/Pairing.swift Shared/CanvasVideo.swift Mac/CanvasEncoder.swift Phone/CanvasDecoder.swift Tests/CanvasCodecTests.swift -o "$output/codec"
"$output/codec"
