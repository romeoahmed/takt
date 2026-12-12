// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI

struct AudioCanvas: View {
  let title: String
  let byline: String?
  let artwork: CGImage?

  var body: some View {
    GeometryReader { geometry in
      let size = geometry.size
      let compact = size.height < 200
      let layout =
        compact ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
      let edge =
        compact ? min(88, size.height, size.width / 4) : min(320, size.height - 100, size.width)
      layout {
        if let artwork {
          Image(decorative: artwork, scale: 2)
            .resizable().scaledToFit()
            .clipShape(.rect(cornerRadius: compact ? 6 : 10))
            .shadow(color: .black.opacity(0.16), radius: 6, y: 3)
            .frame(maxWidth: edge, maxHeight: edge)
        } else {
          let side = min(140, edge)
          Image(systemName: "waveform")
            .font(.system(size: side * 0.46, weight: .medium))
            .foregroundStyle(.tint)
            .frame(width: side, height: side)
            .background(.tint.opacity(0.12), in: .rect(cornerRadius: side * 0.2))
            .accessibilityHidden(true)
        }
        VStack(alignment: compact ? .leading : .center, spacing: 4) {
          Text(title).font(.title3.weight(.semibold)).lineLimit(2).help(title)
          if let byline {
            Text(byline).foregroundStyle(.secondary).lineLimit(compact ? 1 : 2).help(byline)
          }
        }
        .multilineTextAlignment(compact ? .leading : .center)
        .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: 540)
      .frame(width: size.width, height: size.height)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("audioDetails")
    }
    .padding(16)
  }
}

#Preview("Audio without artwork") {
  AudioCanvas(
    title: "Piano Concerto No. 3 in D Minor, Op. 30 — I. Allegro ma non tanto.m4a",
    byline: nil, artwork: nil
  )
  .frame(width: 340, height: 140)
}
