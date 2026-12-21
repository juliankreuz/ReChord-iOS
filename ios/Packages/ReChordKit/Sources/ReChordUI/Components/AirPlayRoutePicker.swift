// ReChordUI — Native AirPlay 2 / USB DAC / Bluetooth route picker via AVKit.
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import AVKit
import SwiftUI

#if os(iOS)
public struct AirPlayRoutePicker: UIViewRepresentable {
    public let tintColor: Color

    public init(tintColor: Color = .primary) {
        self.tintColor = tintColor
    }

    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = false
        picker.tintColor = UIColor(tintColor)
        picker.activeTintColor = UIColor.white
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = UIColor(tintColor)
    }
}
#else
public struct AirPlayRoutePicker: View {
    public let tintColor: Color

    public init(tintColor: Color = .primary) {
        self.tintColor = tintColor
    }

    public var body: some View {
        Image(systemName: "airplayaudio")
            .foregroundStyle(tintColor)
    }
}
#endif
