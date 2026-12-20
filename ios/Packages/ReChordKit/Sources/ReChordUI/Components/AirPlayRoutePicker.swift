// ReChordUI — Native AirPlay 2 / USB DAC / Bluetooth route picker via AVKit.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVKit
import SwiftUI

#if os(iOS)
public struct AirPlayRoutePicker: UIViewRepresentable {
    public init() {}

    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = .label
        picker.activeTintColor = UIColor(ReChordPalette.accent)
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
#else
public struct AirPlayRoutePicker: View {
    public init() {}

    public var body: some View {
        Image(systemName: "airplayaudio")
    }
}
#endif
