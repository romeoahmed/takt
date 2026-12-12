// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import SwiftUI

struct MediaInspector: View {
  let window: PlayerWindow

  var body: some View {
    if let player = window.playback, let info = player.info {
      let groups = sections(info, player)
      let folder = info.url.deletingLastPathComponent().path
      ScrollView {
        VStack(alignment: .leading, spacing: 9) {
          Text(window.title).font(.title3.weight(.semibold)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
          Text(summary(info.fileDetails)).font(.callout)
          DetailRows(
            fields: [.init("Duration", mediaTimeLabel(player.duration.seconds))]
              + info.fileDetails.filter { !$0.prominent })
          HStack {
            Image(systemName: "folder").accessibilityHidden(true)
            Text(folder).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
              .help(folder)
            Spacer(minLength: 0)
            Button("Reveal in Finder", systemImage: "arrow.up.forward.square") { window.reveal() }
              .labelStyle(.iconOnly).buttonStyle(.borderless).help("Reveal in Finder")
          }.font(.callout)
          ForEach(groups) { group in
            Divider()
            DetailSection(group: group)
          }
        }
        .padding(16)
      }
      .safeAreaInset(edge: .bottom) {
        Button("Copy Details", systemImage: "doc.on.doc") {
          let file =
            [
              MediaField("Name", window.title),
              .init("Duration", mediaTimeLabel(player.duration.seconds)),
            ]
            + info.fileDetails + [.init("Location", info.url.path)]
          let report = ([DetailGroup(id: .file, fields: file)] + groups)
            .map(\.report).joined(separator: "\n\n")
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(report, forType: .string)
        }.padding(12).frame(maxWidth: .infinity).background(.bar)
      }
    } else if let error = window.error {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text(window.title).font(.title3.weight(.semibold))
          if let file = window.currentFile {
            Text(file.path).foregroundStyle(.secondary)
          }
          Divider()
          Text(error.localizedDescription)
          if let failure = error as? FFmpegError {
            Text(verbatim: "FFmpeg · \(String(failure.status)) · \(failure.diagnostic)")
              .monospacedDigit()
          } else if let detail = (error as? PlaybackError)?.diagnostic {
            Text(verbatim: detail)
          }
        }
        .textSelection(.enabled).padding()
      }
    } else {
      ContentUnavailableView("No File Selected", systemImage: "info.circle")
    }
  }

  private func summary(_ fields: [MediaField]) -> String {
    fields.filter(\.prominent).map(\.value).joined(separator: " · ")
  }

  private func sections(_ info: MediaInfo, _ player: Playback) -> [DetailGroup] {
    var groups: [DetailGroup] = []
    if let video = info.videoTrack {
      let format = player.videoFormat
      var fields = [MediaField("Codec", video.codec, prominent: true)]
      if let format {
        let size = format.displaySize
        fields.append(
          .init(
            "Display Size", "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))",
            prominent: true))
      }
      if let rate = video.frameRate {
        fields.append(.init("Reported Frame Rate", rate, prominent: true))
      }
      groups.append(
        .init(
          id: .video, subtitle: summary(fields),
          fields: fields + (format?.details ?? []) + video.details))
      let color = (format?.colorDetails ?? []) + video.colorDetails
      if !color.isEmpty {
        groups.append(
          .init(id: .color, subtitle: summary(color), fields: color))
      }
    }
    if let current = info.audioTrack {
      var tracks = info.audioTracks.map { track -> [MediaField] in
        let label: LocalizedStringResource =
          info.audioTracks.count > 1 && track.id == current.id
          ? LocalizedStringResource("Selected", comment: "The audio track currently playing")
          : LocalizedStringResource("Track", comment: "Name of an audio track")
        return [.init(label, track.title), .init("Codec", track.codec)] + track.details
      }
      if !info.hasVideo {
        var tags: [MediaField] = []
        if let title = info.title { tags.append(.init("Title", title)) }
        if let artist = info.artist { tags.append(.init("Artist", artist)) }
        if let album = info.album { tags.append(.init("Album", album)) }
        if !tags.isEmpty { tracks.insert(tags, at: 0) }
      }
      let description = summary([.init("Codec", current.codec, prominent: true)] + current.details)
      groups.append(.init(id: .audio, subtitle: description, sections: tracks))
    }
    if info.hasVideo {
      var fields = [MediaField("Selected Track", player.subtitleLabel)]
      if let track = player.subtitleTrack, let selected = player.subtitleSelection {
        let source = LocalizedStringResource(
          "Source", comment: "Where the subtitle track comes from")
        switch selected {
        case .embedded: fields.append(.init(source, .localized("Embedded")))
        case .external(let url):
          fields.append(.init(source, .localized("External")))
          fields.append(.init("Format", url.pathExtension.uppercased()))
        }
        fields.append(.init("Renderer", track.rendererName))
        if let layout = track.layout { fields.append(layout) }
      }
      for track in info.subtitleTracks { fields.append(.init(verbatim: track.title, track.codec)) }
      groups.append(.init(id: .subtitles, subtitle: player.subtitleLabel, fields: fields))
    }
    if !info.chapters.isEmpty {
      let count = info.chapters.count.formatted()
      groups.append(
        .init(
          id: .chapters, subtitle: count,
          fields: [.init("Count", count)]
            + info.chapters.map { .init(verbatim: mediaTimeLabel($0.start.seconds), $0.title) }))
    }
    return groups
  }
}

struct DetailGroup: Identifiable {
  enum ID: String { case file, video, color, audio, subtitles, chapters }
  let id: ID
  var storageKey: String { "details." + id.rawValue }
  var title: LocalizedStringResource {
    switch id {
    case .file: "File"
    case .video: "Video"
    case .color: "Color & Dynamic Range"
    case .audio: "Audio"
    case .subtitles: "Subtitles"
    case .chapters: "Chapters"
    }
  }
  var subtitle = ""
  let sections: [[MediaField]]

  var report: String {
    let rows = sections.map { fields in
      fields.map { "\($0.label): \($0.value)" }.joined(separator: "\n")
    }
    return String(localized: title) + "\n" + rows.joined(separator: "\n\n")
  }
}

extension DetailGroup {
  fileprivate init(id: ID, subtitle: String = "", fields: [MediaField]) {
    self.init(id: id, subtitle: subtitle, sections: [fields])
  }
}

private struct DetailSection: View {
  let group: DetailGroup
  @SceneStorage private var expanded: Bool

  init(group: DetailGroup) {
    self.group = group
    _expanded = SceneStorage(wrappedValue: false, group.storageKey)
  }

  var body: some View {
    DisclosureGroup(isExpanded: $expanded) {
      ForEach(group.sections.indices, id: \.self) { index in
        if index > 0 { Divider().padding(.vertical, 4) }
        DetailRows(fields: group.sections[index]).padding(.top, 6)
      }
    } label: {
      VStack(alignment: .leading, spacing: 3) {
        Text(group.title).font(.headline)
        if !expanded {
          Text(group.subtitle).font(.callout).lineLimit(2).truncationMode(.middle)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture { expanded.toggle() }
    }
  }
}

private struct DetailRows: View {
  let fields: [MediaField]
  var body: some View {
    VStack(spacing: 7) {
      ForEach(fields.indices, id: \.self) { index in
        let field = fields[index]
        HStack(alignment: .firstTextBaseline) {
          Text(field.label).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 4)
          Text(field.value).multilineTextAlignment(.trailing)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
      }
    }.foregroundStyle(.primary).monospacedDigit()
  }
}

extension VideoPicture.Format {
  fileprivate var details: [MediaField] {
    var rows = [MediaField("Decoder", decoder.rawValue)]
    if pixelAspectRatio.x != pixelAspectRatio.y {
      rows.append(.init("Pixel Aspect", "\(pixelAspectRatio.x):\(pixelAspectRatio.y)"))
    }
    if let aperture = cleanAperture {
      rows.append(.init("Clean Aperture", "\(Int(aperture.width)) × \(Int(aperture.height))"))
    }
    let angle = Int((atan2(transform.b, transform.a) * 180 / .pi).rounded())
    if angle != 0 { rows.append(.init("Rotation", "\(angle)°")) }
    return rows
  }

  fileprivate var colorDetails: [MediaField] {
    let range =
      switch hdr {
      case .pq: "HDR (PQ)"
      case .hlg: "HLG"
      case nil: "SDR"
      }
    var rows = [MediaField("Dynamic Range", range, prominent: true)]
    if case .pq(let mastering, let light) = hdr {
      if let mastering {
        let minimum = (Double(mastering.minimum) / 10000).formatted(
          .number.precision(.fractionLength(0...4)))
        let maximum = Double(mastering.maximum) / 10000
        rows.append(
          .init("Mastering Display", "\(minimum) – \(maximum.formatted()) cd/m²"))
      }
      if let light {
        if light.maxCLL > 0 {
          rows.append(
            .init(
              LocalizedStringResource(
                "MaxCLL",
                comment: "Maximum content light level. Keep the abbreviation MaxCLL in English."),
              "\(light.maxCLL.formatted()) cd/m²"))
        }
        if light.maxFALL > 0 {
          rows.append(
            .init(
              LocalizedStringResource(
                "MaxFALL",
                comment:
                  "Maximum frame-average light level. Keep the abbreviation MaxFALL in English."),
              "\(light.maxFALL.formatted()) cd/m²"))
        }
      }
    }
    return rows
  }
}
