// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import SwiftUI
import UniformTypeIdentifiers

extension FocusedValues {
  @Entry var openMovie: Binding<Bool>?
}

struct ContentView: View {
  private struct Selection: Equatable {
    let url: URL
    let id = UUID()
  }

  private enum Movie {
    case empty
    case loading(Selection)
    case ready(Selection, PictureRenderer)
    case failed(Selection?, String)

    var selection: Selection? {
      switch self {
      case .empty: nil
      case .loading(let selection), .ready(let selection, _): selection
      case .failed(let selection, _): selection
      }
    }
  }

  @State private var importing = false
  @State private var movie = Movie.empty

  var body: some View {
    ZStack {
      switch movie {
      case .empty:
        openButton
      case .loading:
        ProgressView("Opening movie…")
      case .failed(_, let failure):
        ContentUnavailableView {
          Label("Couldn’t Open Movie", systemImage: "film")
        } description: {
          Text(failure)
        } actions: {
          openButton
        }
      case .ready(let selection, let renderer):
        Color.black
        PictureView(renderer: renderer)
          .id(selection.id)
          .aspectRatio(renderer.picture.displaySize, contentMode: .fit)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("First video frame")
          .accessibilityIdentifier("videoPicture")
      }
    }
    .frame(minWidth: 360, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
    .navigationTitle(movie.selection?.url.lastPathComponent ?? "Takt")
    .focusedSceneValue(\.openMovie, $importing)
    .fileImporter(isPresented: $importing, allowedContentTypes: [.movie]) { result in
      switch result {
      case .success(let url):
        movie = .loading(Selection(url: url))
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled {
          movie = .failed(nil, error.localizedDescription)
        }
      }
    }
    .onDisappear { movie = .empty }
    .task(id: movie.selection) {
      guard case .loading(let request) = movie else { return }
      do {
        let picture = try await FirstPicture.read(from: request.url)
        try Task.checkCancellation()
        guard movie.selection == request else { return }
        let renderer = try PictureRenderer(picture) { message in
          guard movie.selection == request else { return }
          movie = .failed(request, message)
        }
        movie = .ready(request, renderer)
      } catch {
        if !Task.isCancelled && movie.selection == request {
          movie = .failed(request, error.localizedDescription)
        }
      }
    }
  }

  private var openButton: some View {
    Button("Open File…") { importing = true }
      .controlSize(.large)
  }
}

#Preview { ContentView() }
