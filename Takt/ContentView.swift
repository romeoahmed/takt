// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import SwiftUI
import UniformTypeIdentifiers

extension FocusedValues {
  @Entry var openMovie: Binding<Bool>?
}

struct ContentView: View {
  @State private var importing = false
  @State private var url: URL?
  @State private var playback: Playback?
  @State private var openError: String?

  var body: some View {
    VStack(spacing: 0) {
      if let error = openError ?? playback?.failure {
        ContentUnavailableView {
          Label("Couldn’t Open Movie", systemImage: "film")
        } description: {
          Text(error)
        } actions: {
          openButton
        }
      } else if let playback, let info = playback.info {
        ZStack {
          Color.black
          if info.hasVideo {
            PictureView(playback: playback)
              .id(playback.id)
              .aspectRatio(playback.displaySize, contentMode: .fit)
              .accessibilityElement(children: .ignore)
              .accessibilityLabel("Video")
              .accessibilityIdentifier("videoPicture")
          } else {
            Image(systemName: "waveform").font(.largeTitle).foregroundStyle(.white)
              .accessibilityLabel("Audio")
          }
        }
        Transport(playback: playback)
      } else if playback != nil {
        ProgressView("Opening movie…")
      } else {
        openButton
      }
    }
    .frame(minWidth: 360, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
    .navigationTitle(url?.lastPathComponent ?? "Takt")
    .focusedSceneValue(\.openMovie, $importing)
    .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .audio]) { result in
      switch result {
      case .success(let file):
        playback?.close()
        url = file
        openError = nil
        playback = Playback()
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled {
          playback?.close()
          playback = nil
          url = nil
          openError = error.localizedDescription
        }
      }
    }
    .task(id: playback?.id) {
      if let url, let playback {
        await playback.open(
          url, hardware: !UserDefaults.standard.bool(forKey: "TaktSoftwareDecoding"))
      }
    }
    .onDisappear {
      playback?.close()
      playback = nil
      url = nil
    }
  }

  private var openButton: some View {
    Button("Open File…") { importing = true }.controlSize(.large)
  }
}

private struct Transport: View {
  let playback: Playback
  @State private var scrub: Double?

  var body: some View {
    let end = playback.duration.seconds
    let sliderRange = 0...max(0.001, end)
    let current = scrub ?? playback.position.seconds
    let time = Duration.TimeFormatStyle(
      pattern: .minuteSecond(padMinuteToLength: 1, roundFractionalSeconds: .down))
    let elapsed = Duration.seconds(current).formatted(time)
    HStack {
      Button(
        playback.finished ? "Replay" : playback.playing ? "Pause" : "Play",
        systemImage: playback.finished
          ? "arrow.counterclockwise" : playback.playing ? "pause.fill" : "play.fill"
      ) {
        playback.toggle()
      }.labelStyle(.iconOnly).keyboardShortcut(.space, modifiers: [])
      Text(elapsed).monospacedDigit()
        .accessibilityIdentifier("elapsedTime")
      Slider(
        value: Binding(get: { min(max(0, current), sliderRange.upperBound) }, set: { scrub = $0 }),
        in: sliderRange
      ) {
        Text("Playback position")
      } onEditingChanged: { editing in
        if !editing, let scrub {
          playback.seek(to: CMTime(seconds: scrub, preferredTimescale: 1_000_000))
          self.scrub = nil
        }
      }
      .labelsHidden()
      .accessibilityLabel("Playback position")
      .accessibilityValue(Text(elapsed))
      .accessibilityIdentifier("playbackPosition")
      Text(Duration.seconds(end).formatted(time)).monospacedDigit()
    }
    .padding()
  }
}

#Preview { ContentView() }
