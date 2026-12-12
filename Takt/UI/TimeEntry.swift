// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreMedia
import SwiftUI

private func clockFormat(_ seconds: Double) -> Duration.TimeFormatStyle {
  .time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)
}

func mediaTimeLabel(_ seconds: Double) -> String {
  guard seconds.isFinite else { return "—" }
  return Duration.seconds(seconds.rounded(.down)).formatted(clockFormat(seconds))
}

func mediaTimeText(_ seconds: Double) -> Text {
  guard seconds.isFinite else { return Text(verbatim: "—") }
  return Text(Duration.seconds(seconds.rounded(.down)), format: clockFormat(seconds))
}

func signedSeconds(_ value: Double) -> String {
  let number = value.formatted(.number.sign(strategy: .always()).precision(.fractionLength(0...2)))
  return String(localized: "\(number) s", comment: "Signed time offset in seconds")
}

func preciseTime(_ seconds: Double) -> String {
  guard seconds.isFinite else { return "—" }
  return Duration.seconds(seconds).formatted(
    .time(pattern: .hourMinuteSecond(padHourToLength: 2, fractionalSecondsLength: 3)).locale(
      Locale(identifier: "en_US_POSIX")))
}

func spokenMediaTime(_ seconds: Double) -> Text {
  guard seconds.isFinite else { return Text("Unknown") }
  return Text(
    Duration.seconds(seconds.rounded(.down)),
    format: .units(allowed: [.hours, .minutes, .seconds], width: .wide))
}

// Timecodes need neither spelling corrections nor synchronous data detection
// when Return ends editing. Configure only this sheet's field editor.
private struct TimeField: NSViewRepresentable {
  @Binding var text: String

  final class Field: NSTextField {
    var changed: ((String) -> Void)?

    override func textDidBeginEditing(_ notification: Notification) {
      super.textDidBeginEditing(notification)
      (currentEditor() as? NSTextView)?.enabledTextCheckingTypes = 0
    }

    override func textDidChange(_ notification: Notification) {
      super.textDidChange(notification)
      changed?(stringValue)
    }
  }

  func makeNSView(context: Context) -> Field {
    let field = Field()
    field.bezelStyle = .roundedBezel
    field.placeholderString = "1:23:45.000"
    field.userInterfaceLayoutDirection = .leftToRight
    field.setAccessibilityLabel(String(localized: "Go to Time"))
    return field
  }

  func updateNSView(_ field: Field, context: Context) {
    field.changed = { text = $0 }
    if field.stringValue != text { field.stringValue = text }
  }
}

struct TimeEntry: View {
  let window: PlayerWindow
  @FocusState private var editing: Bool
  @State private var text = ""
  @Environment(\.dismiss) private var dismiss

  static func seconds(_ text: String, from current: Double) -> Double? {
    // Accept local decimal digits and separators, including the direction marks around signed numbers.
    var input = ""
    for scalar in text.trimmingCharacters(in: .whitespaces).unicodeScalars {
      if scalar.properties.isBidiControl { continue }
      if scalar.properties.numericType == .decimal, let digit = scalar.properties.numericValue {
        input += String(Int(digit))
      } else {
        switch scalar {
        case "−": input += "-"
        case ",", "٫": input += "."
        default: input.unicodeScalars.append(scalar)
        }
      }
    }
    let relative = input.first == "+" || input.first == "-"
    let parts = input.dropFirst(relative ? 1 : 0).split(
      separator: ":", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count) else { return nil }
    var time = 0.0
    for (i, part) in parts.enumerated() {
      guard part.allSatisfy({ $0.isNumber || $0 == "." }), let number = Double(part),
        number.isFinite, number >= 0,
        i == 0 || number < 60, i == parts.count - 1 || !part.contains(".")
      else { return nil }
      time = time * 60 + number
    }
    let target = relative ? current + (input.first == "-" ? -time : time) : time
    return target.isFinite ? target : nil
  }

  private var target: Double? {
    Self.seconds(text, from: window.playback?.currentTime.seconds ?? 0)
  }

  private func submit() {
    guard let target else { return }
    window.seek(to: target)
    dismiss()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Go to Time").font(.headline)
      VStack(alignment: .leading, spacing: 6) {
        TimeField(text: $text)
          .frame(minWidth: 260, maxWidth: .infinity)
          .focused($editing)
          .onAppear { editing = true }
        Text("Enter a time like 1:23 or skip ahead with +15.")
          .font(.callout).foregroundStyle(.secondary)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(
          LocalizedStringResource("Go", comment: "Seek to the entered playback time"),
          action: submit
        ).keyboardShortcut(.defaultAction).disabled(target == nil)
      }
    }.frame(idealWidth: 280, maxWidth: 320).padding(20)
  }
}
