// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import AppKit
import CoreVideo
import Metal
import QuartzCore
import SwiftUI

struct PictureView: NSViewRepresentable {
  let playback: Playback

  func makeNSView(context: Context) -> VideoDisplay {
    let view = VideoDisplay()
    do { try view.connect(playback) } catch { Task { playback.fail(error) } }
    return view
  }

  func updateNSView(_ view: VideoDisplay, context: Context) {
    // Observe picture changes only while paused so a completed seek wakes the display link.
    if !playback.isPlaying { _ = playback.picture }
    view.wake()
  }

  static func dismantleNSView(_ view: VideoDisplay, coordinator: ()) { view.stop() }
}

@MainActor
final class VideoDisplay: NSView, @preconcurrency CAMetalDisplayLinkDelegate {
  private let surface = CAMetalLayer()
  private var link: CAMetalDisplayLink?
  private var renderer: PictureRenderer?
  private weak var playback: Playback?
  private var lastPresentedTime: CMTime?
  private var needsRedraw = true

  func connect(_ playback: Playback) throws {
    self.playback = playback
    let renderer = try PictureRenderer()
    self.renderer = renderer
    surface.device = renderer.device
    surface.pixelFormat = .bgra8Unorm
    surface.colorspace = CGColorSpace(name: CGColorSpace.itur_709)
    layer = surface
    wantsLayer = true
    let link = CAMetalDisplayLink(metalLayer: surface)
    self.link = link
    link.delegate = self
    link.add(to: .main, forMode: .common)
  }

  func wake() { link?.isPaused = false }
  func stop() { link?.invalidate() }

  override func layout() {
    super.layout()
    let size = convertToBacking(bounds).size
    if size.width > 0 && size.height > 0 && size != surface.drawableSize {
      surface.drawableSize = size
      needsRedraw = true
      wake()
    }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
    guard let playback, let renderer, !renderer.isDrawing else { return }
    let host = CMTime(
      seconds: update.targetPresentationTimestamp, preferredTimescale: 1_000_000_000)
    playback.selectPicture(
      at: CMSyncConvertTime(
        host, from: CMClockGetHostTimeClock(), to: playback.synchronizer.timebase))
    let picture = playback.picture
    if needsRedraw || picture?.time != lastPresentedTime {
      do {
        let colorSpace = picture?.image.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709)
        if surface.colorspace != colorSpace {
          surface.colorspace = colorSpace
          return  // The next display-link drawable inherits the new color space.
        }
        try renderer.draw(picture, on: update.drawable, layer: surface) { [weak playback] message in
          playback?.fail(PlaybackError(message))
        }
        needsRedraw = false
        lastPresentedTime = picture?.time
      } catch { playback.fail(error) }
    }
    link.isPaused = !playback.isPlaying
  }
}

@MainActor
private final class PictureRenderer {
  let device: any MTLDevice
  private let queue: any MTL4CommandQueue
  private let allocator: any MTL4CommandAllocator
  private let command: any MTL4CommandBuffer
  private(set) var isDrawing = false
  private let pipeline: any MTLRenderPipelineState
  private let arguments: any MTL4ArgumentTable
  private let resources: any MTLResidencySet
  private let parameters: any MTLBuffer
  private var planes: [any MTLTexture] = []

  init() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeMTL4CommandQueue(),
      let allocator = device.makeCommandAllocator(), let command = device.makeCommandBuffer(),
      let buffer = device.makeBuffer(
        length: MemoryLayout<PictureParameters>.stride, options: .storageModeShared)
    else { throw PlaybackError("Could not start the Metal display.") }
    self.device = device
    self.queue = queue
    self.allocator = allocator
    self.command = command
    parameters = buffer
    pipeline = try Self.makePipeline(device: device)
    let table = MTL4ArgumentTableDescriptor()
    table.maxBufferBindCount = 1
    table.maxTextureBindCount = 2
    arguments = try device.makeArgumentTable(descriptor: table)
    arguments.setAddress(buffer.gpuAddress, index: 0)
    resources = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
  }

  private static func makePipeline(device: any MTLDevice) throws -> any MTLRenderPipelineState {
    guard let library = device.makeDefaultLibrary() else {
      throw PlaybackError("Could not load the video shaders.")
    }
    func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
      let descriptor = MTL4LibraryFunctionDescriptor()
      descriptor.library = library
      descriptor.name = name
      return descriptor
    }
    let descriptor = MTL4RenderPipelineDescriptor()
    descriptor.vertexFunctionDescriptor = function("pictureVertex")
    descriptor.fragmentFunctionDescriptor = function("pictureFragment")
    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
    let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
    return try compiler.makeRenderPipelineState(
      descriptor: descriptor, compilerTaskOptions: nil)
  }

  private static func makePlanes(image: CVReadOnlyPixelBuffer, device: any MTLDevice) throws
    -> [any MTLTexture]
  {
    let planes = image.planeProperties
    guard planes.count == 2 else { throw PlaybackError("Expected luma and chroma planes.") }
    var textures: [any MTLTexture] = []
    try image.withUnsafeBackingIOSurfaceIfPresent { surface in
      for (index, plane) in planes.enumerated() {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
          pixelFormat: index == 0 ? .r8Unorm : .rg8Unorm,
          width: plane.size.width, height: plane.size.height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard
          let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: index)
        else {
          throw PlaybackError("Could not read a video texture.")
        }
        textures.append(texture)
      }
    }
    guard !textures.isEmpty
    else { throw PlaybackError("The video frame has no displayable pixel surface.") }
    return textures
  }

  func draw(
    _ picture: VideoPicture?, on drawable: any CAMetalDrawable, layer: CAMetalLayer,
    onFailure: @escaping @MainActor (String) -> Void
  ) throws {
    resources.removeAllAllocations()
    planes = try picture.map { try Self.makePlanes(image: $0.image, device: device) } ?? []
    if let picture {
      let full =
        picture.image.pixelFormatType.rawValue == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
      let range: SIMD4<Float> =
        full ? [0, 1, 128 / 255, 1] : [16 / 255, 255 / 219, 128 / 255, 255 / 224]
      let values = PictureParameters(
        vertices: picture.vertices, range: range,
        lumaCoefficients: picture.lumaCoefficients, chromaOffset: picture.chromaOffset)
      parameters.contents().storeBytes(of: values, as: PictureParameters.self)
      resources.addAllocation(parameters)
      for (index, plane) in planes.enumerated() {
        arguments.setTexture(plane.gpuResourceID, index: index)
        resources.addAllocation(plane)
      }
    }
    resources.commit()
    let pass = MTL4RenderPassDescriptor()
    pass.colorAttachments[0].texture = drawable.texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
    allocator.reset()
    command.beginCommandBuffer(allocator: allocator)
    command.useResidencySet(resources)
    command.useResidencySet(layer.residencySet)
    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
      command.endCommandBuffer()
      throw PlaybackError("Could not draw the video frame.")
    }
    if picture != nil {
      encoder.setRenderPipelineState(pipeline)
      encoder.setArgumentTable(arguments, stages: [.vertex, .fragment])
      encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
    encoder.endEncoding()
    command.endCommandBuffer()
    isDrawing = true
    let options = MTL4CommitOptions()
    // The GPU still uses the frame-pool lease, plane textures and allocator until this callback.
    options.addFeedbackHandler { [self, picture] feedback in
      withExtendedLifetime(picture) {}
      let message = feedback.error?.localizedDescription
      Task { @MainActor in
        isDrawing = false
        if let message { onFailure(message) }
      }
    }
    queue.waitForDrawable(drawable)
    queue.commit([command], options: options)
    queue.signalDrawable(drawable)
    drawable.present()
  }
}
