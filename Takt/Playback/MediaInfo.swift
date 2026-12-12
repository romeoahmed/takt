// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CFFmpeg
import CoreMedia
import Foundation
import ImageIO

struct MediaTrack: Identifiable, Sendable {
  let id: Int32
  let number: Int
  let name: String?
  let language: String?
  let roles: [LocalizedStringResource]
  let codec: String
  let end: CMTime
  let reportedFPS: Double?
  let details: [MediaField]
  let colorDetails: [MediaField]

  var frameRate: String? {
    reportedFPS.map {
      let rate = $0.formatted(.number.precision(.fractionLength(0...3)))
      return String(
        localized: "\(rate) fps", comment: "Video frame rate in frames per second")
    }
  }

  var title: String {
    let language = language.map { Locale.current.localizedString(forLanguageCode: $0) ?? $0 }
    let parts = [name, language].compactMap { $0 } + roles.map { String(localized: $0) }
    return parts.isEmpty
      ? String(
        localized: "Track \(number)",
        comment: "Fallback name for an unnamed audio or subtitle track")
      : parts.joined(separator: " · ")
  }
  var label: String { "\(title) (\(codec))" }
}

struct Chapter: Identifiable, Sendable {
  let id: Int
  let name: String?
  let start: CMTime
  var title: String {
    name ?? String(localized: "Chapter \(id + 1)", comment: "Fallback name for an untitled chapter")
  }
}

private func tag(_ key: String, in metadata: OpaquePointer?) -> String? {
  guard let entry = av_dict_get(metadata, key, nil, 0) else { return nil }
  let value = String(cString: entry.pointee.value).trimmingCharacters(in: .whitespacesAndNewlines)
  return value.isEmpty ? nil : value
}

struct MediaInfo: Sendable {
  let url: URL
  let videoTrack: MediaTrack?
  let videoRasterSize: CGSize
  let audioTracks: [MediaTrack]
  var audioTrack: MediaTrack?
  let subtitleTracks: [MediaTrack]
  let chapters: [Chapter]
  let containerDuration: CMTime
  let origin: CMTime
  let fileDetails: [MediaField]
  let artwork: CGImage?
  let title: String?
  let artist: String?
  let album: String?

  var audioFrameDuration: CMTime?
  var hasAudio: Bool { audioTrack != nil }
  var hasVideo: Bool { videoTrack != nil }
  var duration: CMTime {
    func end(of track: MediaTrack?) -> CMTime {
      guard let track else { return .zero }
      return track.end.isNumeric ? track.end : containerDuration
    }
    return max(end(of: videoTrack), end(of: audioTrack))
  }

  var byline: String? {
    let parts = [artist, album].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

extension MediaInput {
  func inspect() throws -> MediaInfo {
    let format = context.pointee
    let origin =
      format.start_time == TaktNoTimestamp
      ? CMTime.zero : CMTime(value: format.start_time, timescale: AV_TIME_BASE)
    let videoTrack = preferred(
      tracks(AVMEDIA_TYPE_VIDEO, origin: origin), AVMEDIA_TYPE_VIDEO)
    let audioTracks = tracks(AVMEDIA_TYPE_AUDIO, origin: origin)
    let audioTrack = preferred(
      audioTracks, AVMEDIA_TYPE_AUDIO, relatedTo: videoTrack?.id ?? -1)
    let subtitleTracks = tracks(AVMEDIA_TYPE_SUBTITLE, origin: origin)
    let chapters = (0..<Int(format.nb_chapters)).compactMap { index -> Chapter? in
      guard let chapter = format.chapters[index]?.pointee else { return nil }
      let start = mediaTime(chapter.start, in: chapter.time_base) - origin
      guard start.isNumeric else { return nil }
      return Chapter(
        id: index, name: tag("title", in: chapter.metadata),
        start: max(.zero, start))
    }.sorted { $0.start < $1.start }
    guard videoTrack != nil || audioTrack != nil else {
      throw PlaybackError("The file has no supported audio or video track.")
    }
    let containerDuration = CMTime(value: max(0, format.duration), timescale: AV_TIME_BASE)
    // Ogg comments can live on the audio stream. A movie's audio track title
    // describes a mix or language, so it must not become the movie title.
    let audioTags =
      videoTrack == nil && audioTracks.count == 1
      ? audioTrack.flatMap { streams[Int($0.id)]?.pointee.metadata } : nil
    func metadata(_ key: String) -> String? {
      tag(key, in: format.metadata) ?? tag(key, in: audioTags)
    }
    let videoRasterSize = videoTrack.map { track in
      let parameters = streams[Int(track.id)]!.pointee.codecpar.pointee
      return CGSize(width: Int(parameters.width), height: Int(parameters.height))
    }
    return MediaInfo(
      url: url, videoTrack: videoTrack, videoRasterSize: videoRasterSize ?? .zero,
      audioTracks: audioTracks, audioTrack: audioTrack, subtitleTracks: subtitleTracks,
      chapters: chapters,
      containerDuration: containerDuration, origin: origin,
      fileDetails: fileDetails(format), artwork: embeddedArtwork(),
      title: metadata("title"), artist: metadata("artist") ?? metadata("album_artist"),
      album: metadata("album"))
  }

  private func embeddedArtwork() -> CGImage? {
    // FFmpeg labels ID3 and FLAC front covers. Keep file order within each
    // group so an unreadable cover can fall back to the next attached picture.
    let pictures = streams.compactMap { stream -> (front: Bool, packet: AVPacket)? in
      guard let stream = stream?.pointee,
        stream.disposition & AV_DISPOSITION_ATTACHED_PIC != 0,
        stream.disposition & AV_DISPOSITION_TIMED_THUMBNAILS == 0
      else { return nil }
      return (tag("comment", in: stream.metadata) == "Cover (front)", stream.attached_pic)
    }.sorted { $0.front && !$1.front }

    // Decode once on the reader queue. SwiftUI and Now Playing share this image.
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 1024,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    for (_, packet) in pictures {
      guard let bytes = packet.data, packet.size > 0 else { continue }
      let data = Data(bytes: bytes, count: Int(packet.size))
      if let source = CGImageSourceCreateWithData(data as CFData, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      {
        return image
      }
    }
    return nil
  }

  private func tracks(_ type: AVMediaType, origin: CMTime) -> [MediaTrack] {
    streams.reduce(into: []) { tracks, stream in
      guard let stream = stream?.pointee, let parameters = stream.codecpar?.pointee,
        parameters.codec_type == type, avcodec_find_decoder(parameters.codec_id) != nil,
        stream.disposition & AV_DISPOSITION_ATTACHED_PIC == 0
      else { return }
      let codecName = String(cString: avcodec_get_name(parameters.codec_id))
      let codec: String =
        switch parameters.codec_id {
        case AV_CODEC_ID_H264: "H.264"
        case AV_CODEC_ID_DTS: "DTS"
        case AV_CODEC_ID_MPEG1VIDEO: "MPEG-1"
        case AV_CODEC_ID_MPEG2VIDEO: "MPEG-2"
        case AV_CODEC_ID_MPEG4: "MPEG-4"
        case AV_CODEC_ID_AC3: "AC-3"
        case AV_CODEC_ID_EAC3: "E-AC-3"
        case AV_CODEC_ID_TRUEHD: "TrueHD"
        case AV_CODEC_ID_OPUS: "Opus"
        case AV_CODEC_ID_VORBIS: "Vorbis"
        case AV_CODEC_ID_HDMV_PGS_SUBTITLE: "PGS"
        case AV_CODEC_ID_DVD_SUBTITLE: "VobSub"
        case AV_CODEC_ID_SUBRIP: "SubRip"
        case AV_CODEC_ID_WEBVTT: "WebVTT"
        case AV_CODEC_ID_MOV_TEXT: "Timed Text"
        default: codecName.hasPrefix("pcm_") ? "PCM" : codecName.uppercased()
        }
      let language = tag("language", in: stream.metadata)
      let flags: [(Int32, LocalizedStringResource)] = [
        (AV_DISPOSITION_FORCED, "Forced"), (AV_DISPOSITION_COMMENT, "Commentary"),
        (
          AV_DISPOSITION_HEARING_IMPAIRED,
          LocalizedStringResource(
            "SDH", comment: "Subtitles for people who are deaf or hard of hearing")
        ),
        (AV_DISPOSITION_VISUAL_IMPAIRED, "Audio Description"),
      ]
      let roles = flags.compactMap { stream.disposition & $0.0 != 0 ? $0.1 : nil }
      let rate = stream.avg_frame_rate
      let fps =
        type == AVMEDIA_TYPE_VIDEO && rate.num > 0 && rate.den > 0
        ? Double(rate.num) / Double(rate.den)
        : nil
      tracks.append(
        MediaTrack(
          id: stream.index, number: tracks.count + 1, name: tag("title", in: stream.metadata),
          language: language == "und" ? nil : language, roles: roles,
          codec: codec,
          end: stream.bounds(relativeTo: origin).end, reportedFPS: fps,
          details: trackDetails(parameters),
          colorDetails: type == AVMEDIA_TYPE_VIDEO ? colorDetails(parameters) : []))
    }
  }

  private func preferred(_ tracks: [MediaTrack], _ type: AVMediaType, relatedTo id: Int32 = -1)
    -> MediaTrack?
  {
    let index = preferredStreamIndex(of: type, relatedTo: id)
    return tracks.first { $0.id == index } ?? tracks.first
  }
}

/// Keep track metadata independent of the locale in effect when the file was opened.
struct MediaField: Sendable {
  enum Value: Sendable {
    case text(String)
    case localized(LocalizedStringResource)
    case bytes(Int)
    case bitRate(Int64)
    case sampleRate(Int32)
    case depth(Int32)
    case count(Int)

    var formatted: String {
      switch self {
      case .text(let value): return value
      case .localized(let value): return String(localized: value)
      case .bytes(let bytes): return Int64(bytes).formatted(.byteCount(style: .file))
      case .bitRate(let rate):
        if rate >= 1_000_000 {
          let value = (Double(rate) / 1_000_000).formatted(
            .number.precision(.fractionLength(0...2)))
          return String(localized: "\(value) Mb/s", comment: "Bit rate in megabits per second")
        }
        let value = (Double(rate) / 1000).formatted(.number.precision(.fractionLength(0)))
        return String(localized: "\(value) kb/s", comment: "Bit rate in kilobits per second")
      case .sampleRate(let rate):
        return String(
          localized: "\((Double(rate)/1000).formatted()) kHz",
          comment: "Audio sample rate in kilohertz")
      case .depth(let depth):
        return String(localized: "\(depth)-bit", comment: "Bits per channel or sample")
      case .count(let count): return count.formatted()
      }
    }
  }
  private let name: Value
  private let content: Value
  let prominent: Bool
  var label: String { name.formatted }
  var value: String { content.formatted }

  init(_ label: LocalizedStringResource, _ value: Value, prominent: Bool = false) {
    name = .localized(label)
    content = value
    self.prominent = prominent
  }

  init(_ label: LocalizedStringResource, _ value: String, prominent: Bool = false) {
    self.init(label, .text(value), prominent: prominent)
  }

  init(verbatim label: String, _ value: String) {
    name = .text(label)
    content = .text(value)
    prominent = false
  }
}

extension MediaInput {
  private func fileDetails(_ format: AVFormatContext) -> [MediaField] {
    var rows: [MediaField] = []
    if let name = format.iformat?.pointee.name {
      let container = String(cString: name)
      let label =
        switch container {
        case "matroska,webm": url.pathExtension.lowercased() == "webm" ? "WebM" : "Matroska"
        case "mov,mp4,m4a,3gp,3g2,mj2":
          tag("major_brand", in: format.metadata)?.hasPrefix("qt") == true ? "QuickTime" : "MPEG-4"
        case "mpegts": "MPEG-TS"
        case "mpeg": "MPEG-PS"
        default: container.uppercased()
        }
      rows.append(.init("Container", label, prominent: true))
    }
    if let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
      rows.append(.init("Size", .bytes(bytes), prominent: true))
    }
    if format.bit_rate > 0 { rows.append(.init("Data Rate", .bitRate(format.bit_rate))) }
    let fonts = streams.count { stream in
      let codec = stream?.pointee.codecpar?.pointee.codec_id
      return codec == AV_CODEC_ID_TTF || codec == AV_CODEC_ID_OTF
    }
    if fonts > 0 { rows.append(.init("Embedded Fonts", .count(fonts))) }
    return rows
  }

  private func colorDetails(_ p: AVCodecParameters) -> [MediaField] {
    var rows: [MediaField] = []
    if let description = av_pix_fmt_desc_get(AVPixelFormat(p.format))?.pointee {
      rows.append(.init("Pixel Format", String(cString: description.name)))
      rows.append(.init("Bit Depth", .depth(description.comp.0.depth), prominent: true))
      if description.nb_components >= 3, description.flags & UInt64(AV_PIX_FMT_FLAG_RGB) == 0 {
        let horizontal = 4 >> description.log2_chroma_w
        let vertical = description.log2_chroma_h == 0 ? horizontal : 0
        rows.append(.init("Chroma", "4:\(horizontal):\(vertical)", prominent: true))
      }
    }
    func add(_ label: LocalizedStringResource, _ name: UnsafePointer<CChar>?) {
      guard let name else { return }
      let value = String(cString: name)
      guard value != "unknown", value != "unspecified" else { return }
      let display =
        switch value {
        case "bt709": "BT.709"
        case "bt470bg": "BT.470 BG"
        case "bt2020": "BT.2020"
        case "bt2020nc": "BT.2020 NCL"
        case "smpte432": "P3-D65"
        case "smpte431": "DCI-P3"
        case "smpte240m": "SMPTE 240M"
        case "bt2020c": "BT.2020 CL"
        case "smpte170m": "SMPTE 170M"
        case "smpte2084": "PQ (ST 2084)"
        case "arib-std-b67": "HLG (ARIB STD-B67)"
        case "iec61966-2-1": "sRGB"
        default: value
        }
      rows.append(.init(label, display))
    }
    add("Primaries", av_color_primaries_name(p.color_primaries))
    add("Transfer", av_color_transfer_name(p.color_trc))
    add("Matrix", av_color_space_name(p.color_space))
    if let location = Self.chromaLocation(p.chroma_location) {
      rows.append(.init("Chroma Location", .localized(location)))
    }
    if p.color_range != AVCOL_RANGE_UNSPECIFIED {
      let range = LocalizedStringResource("Range", comment: "Video signal range")
      let value =
        p.color_range == AVCOL_RANGE_JPEG
        ? LocalizedStringResource("Full", comment: "Full-range video signal")
        : LocalizedStringResource("Limited", comment: "Limited-range video signal")
      rows.append(.init(range, .localized(value)))
    }
    return rows
  }

  static func chromaLocation(_ location: AVChromaLocation) -> LocalizedStringResource? {
    switch location {
    case AVCHROMA_LOC_TOPLEFT: return .init("Top Left", comment: "Chroma sample position")
    case AVCHROMA_LOC_BOTTOMLEFT: return .init("Bottom Left", comment: "Chroma sample position")
    case AVCHROMA_LOC_LEFT: return .init("Left", comment: "Chroma sample position")
    case AVCHROMA_LOC_CENTER: return .init("Center", comment: "Chroma sample position")
    case AVCHROMA_LOC_TOP: return .init("Top", comment: "Chroma sample position")
    case AVCHROMA_LOC_BOTTOM: return .init("Bottom", comment: "Chroma sample position")
    default: return nil
    }
  }

  static func level(_ value: Int32, codec: AVCodecID) -> String? {
    guard value != AV_LEVEL_UNKNOWN else { return nil }
    let tenths: Int32
    switch codec {
    case AV_CODEC_ID_H264 where value > 0: tenths = value
    case AV_CODEC_ID_HEVC where value > 0: tenths = value / 3
    case AV_CODEC_ID_AV1 where (0...23).contains(value):
      tenths = (2 + value / 4) * 10 + value % 4
    default: return nil
    }
    return "\(tenths / 10).\(tenths % 10)"
  }

  private func trackDetails(_ p: AVCodecParameters) -> [MediaField] {
    var rows: [MediaField] = []
    if let name = avcodec_profile_name(p.codec_id, p.profile) {
      rows.append(.init("Profile", String(cString: name)))
    }
    if let level = Self.level(p.level, codec: p.codec_id) {
      rows.append(.init("Level", level))
    }
    if p.bit_rate > 0 { rows.append(.init("Bit Rate", .bitRate(p.bit_rate))) }
    if p.codec_type == AVMEDIA_TYPE_VIDEO {
      rows.append(.init("Encoded Size", "\(p.width) × \(p.height)"))
    } else if p.codec_type == AVMEDIA_TYPE_AUDIO {
      var layout = p.ch_layout
      var buffer = [CChar](repeating: 0, count: 128)
      if av_channel_layout_describe(&layout, &buffer, buffer.count) >= 0 {
        let name = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        let channels: MediaField.Value
        switch name {
        case "mono": channels = .localized("Mono")
        case "stereo": channels = .localized("Stereo")
        default: channels = .text(name)
        }
        rows.append(.init("Channel Layout", channels, prominent: true))
      }
      if p.sample_rate > 0 {
        rows.append(
          .init("Sample Rate", .sampleRate(p.sample_rate), prominent: true)
        )
      }
      if p.bits_per_raw_sample > 0 {
        rows.append(.init("Bit Depth", .depth(p.bits_per_raw_sample)))
      }
    }
    return rows
  }
}
