// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreVideo
import Metal
import QuartzCore
import Synchronization

/// Each in-flight draw owns its mutable storage, including any animated subtitle masks.
@MainActor
private final class FrameSlot {
  nonisolated let inFlight = Atomic(false)
  let allocator: any MTL4CommandAllocator
  let parameters: any MTLBuffer
  let resources: any MTLResidencySet
  private let device: any MTLDevice
  private var residencyChanged = false
  private var sourcePicture: VideoPicture?
  private(set) var planes: [any MTLTexture] = []
  private(set) var subtitleTextures: [any MTLTexture] = []
  private(set) var subtitleParameters: (any MTLBuffer)?
  private var masks: [SubtitlePixels?] = []

  init(device: any MTLDevice) throws {
    self.device = device
    guard let allocator = device.makeCommandAllocator(),
      let buffer = device.makeBuffer(
        length: MemoryLayout<PictureParameters>.stride, options: .storageModeShared)
    else { throw PlaybackError.video("Could not allocate a video frame.") }
    self.allocator = allocator
    parameters = buffer
    resources = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
  }

  private func makePlanes(for picture: VideoPicture) throws -> [any MTLTexture] {
    let image = picture.image
    let planes = image.planeProperties
    guard planes.count == 2 else { throw PlaybackError.video("Expected luma and chroma planes.") }
    var textures: [any MTLTexture] = []
    try image.withUnsafeBackingIOSurfaceIfPresent { surface in
      for (index, plane) in planes.enumerated() {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
          pixelFormat: picture.isTenBit
            ? (index == 0 ? .r16Unorm : .rg16Unorm) : (index == 0 ? .r8Unorm : .rg8Unorm),
          width: plane.size.width, height: plane.size.height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard
          let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: index)
        else {
          throw PlaybackError.video("Could not read a video texture.")
        }
        textures.append(texture)
      }
    }
    guard !textures.isEmpty
    else { throw PlaybackError.video("The video frame has no displayable pixel surface.") }
    return textures
  }

  func prepare(
    _ picture: VideoPicture?, quality: VideoQuality, scaler: SpatialScaler?, tiles: [SubtitleTile],
    target: (any MTLTexture)?
  ) throws {
    if picture?.id != sourcePicture?.id {
      for plane in planes { resources.removeAllocation(plane) }
      planes = try picture.map(makePlanes) ?? []
      sourcePicture = picture
      residencyChanged = true
      for plane in planes { resources.addAllocation(plane) }
    }
    if let picture {
      let values = PictureParameters(
        vertices: picture.vertices, range: picture.sampleRange,
        lumaCoefficients: picture.matrix.coefficients, chromaOffset: picture.chromaOffset,
        primaries: picture.hdrPrimaries, highQuality: quality == .standard ? 0 : 1,
        scalerTransfer: scaler?.configuration.curve ?? ScalerTransferNone,
        forExport: target == nil ? 0 : 1)
      parameters.contents().storeBytes(of: values, as: PictureParameters.self)
    }

    try updateSubtitles(
      tiles, transfer: picture?.hdr?.transfer ?? VideoTransferSDR, forExport: target != nil)
    if let target {
      resources.addAllocation(parameters)
      resources.addAllocation(target)
      residencyChanged = true
    }
    if residencyChanged {
      resources.commit()
      residencyChanged = false
    }
  }

  private func updateSubtitles(_ tiles: [SubtitleTile], transfer: VideoTransfer, forExport: Bool)
    throws
  {
    // The previous draw has finished. Reuse matching allocations for animated captions.
    while subtitleTextures.count > tiles.count {
      resources.removeAllocation(subtitleTextures.removeLast())
      masks.removeLast()
      residencyChanged = true
    }
    let stride = MemoryLayout<SubtitleParameters>.stride
    let length = tiles.count * stride
    if let buffer = subtitleParameters, buffer.length < length || length == 0 {
      resources.removeAllocation(buffer)
      subtitleParameters = nil
      residencyChanged = true
    }
    guard !tiles.isEmpty else { return }
    let buffer: any MTLBuffer
    if let subtitleParameters {
      buffer = subtitleParameters
    } else {
      guard let allocated = device.makeBuffer(length: length, options: .storageModeShared) else {
        throw PlaybackError.video("Could not allocate subtitle parameters.")
      }
      resources.addAllocation(allocated)
      subtitleParameters = allocated
      residencyChanged = true
      buffer = allocated
    }
    for (index, tile) in tiles.enumerated() {
      let texture = try subtitleTexture(for: tile, at: index)
      if masks[index] !== tile.pixels {
        masks[index] = tile.pixels
        tile.bytes.withUnsafeBytes {
          texture.replace(
            region: MTLRegionMake2D(0, 0, tile.width, tile.height), mipmapLevel: 0,
            withBytes: $0.baseAddress!, bytesPerRow: tile.width * (tile.tint == nil ? 4 : 1))
        }
      }
      let values = SubtitleParameters(
        bounds: SIMD4(
          Float(tile.bounds.minX), Float(tile.bounds.minY), Float(tile.bounds.width),
          Float(tile.bounds.height)),
        tint: tile.tint ?? [0, 0, 0, -1], transfer: transfer, forExport: forExport ? 1 : 0)
      buffer.contents().storeBytes(
        of: values, toByteOffset: index * stride, as: SubtitleParameters.self)
    }
  }

  private func subtitleTexture(for tile: SubtitleTile, at index: Int) throws -> any MTLTexture {
    let format: MTLPixelFormat = tile.tint == nil ? .bgra8Unorm : .r8Unorm
    if index < subtitleTextures.count {
      let texture = subtitleTextures[index]
      if texture.width == tile.width, texture.height == tile.height, texture.pixelFormat == format {
        return texture
      }
    }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: format, width: tile.width, height: tile.height, mipmapped: false)
    descriptor.storageMode = .shared
    descriptor.usage = .shaderRead
    guard let texture = device.makeTexture(descriptor: descriptor) else {
      throw PlaybackError.video("Could not allocate a subtitle texture.")
    }
    if index < subtitleTextures.count {
      resources.removeAllocation(subtitleTextures[index])
      subtitleTextures[index] = texture
      masks[index] = nil
    } else {
      subtitleTextures.append(texture)
      masks.append(nil)
    }
    residencyChanged = true
    resources.addAllocation(texture)
    return texture
  }
}

@MainActor
final class VideoRenderer {
  let compiler: VideoCompiler
  var device: any MTLDevice { compiler.device }
  private let queue: any MTL4CommandQueue
  private let command: any MTL4CommandBuffer
  private let arguments: any MTL4ArgumentTable
  private let slots: [FrameSlot]
  private var available: FrameSlot? { slots.first { !$0.inFlight.load(ordering: .acquiring) } }
  var hasCapacity: Bool { available != nil }

  init() throws {
    let compiler = try VideoCompiler.current()
    self.compiler = compiler
    let device = compiler.device
    let descriptor = MTL4CommandQueueDescriptor()
    descriptor.label = "Takt Video"
    queue = try device.makeMTL4CommandQueue(descriptor: descriptor)
    guard let command = device.makeCommandBuffer() else {
      throw PlaybackError.video("Could not start the Metal display.")
    }
    self.command = command
    let table = MTL4ArgumentTableDescriptor()
    table.maxBufferBindCount = 1
    table.maxTextureBindCount = 2
    arguments = try device.makeArgumentTable(descriptor: table)
    slots = try [FrameSlot(device: device), FrameSlot(device: device)]
    let uniforms = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    for slot in slots { uniforms.addAllocation(slot.parameters) }
    uniforms.commit()
    queue.addResidencySet(uniforms)
  }

  private func encoder(for target: any MTLTexture, label: String, load: MTLLoadAction) throws
    -> any MTL4RenderCommandEncoder
  {
    let pass = MTL4RenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = load
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
      throw PlaybackError.video("Could not draw the video frame.")
    }
    encoder.label = label
    return encoder
  }

  private func encodePicture(
    _ slot: FrameSlot, pipeline: any MTLRenderPipelineState,
    scaled: (any MTLTexture)? = nil, into encoder: any MTL4RenderCommandEncoder
  ) {
    arguments.setAddress(slot.parameters.gpuAddress, index: 0)
    if let scaled {
      arguments.setTexture(scaled.gpuResourceID, index: 0)
    } else {
      for (index, plane) in slot.planes.enumerated() {
        arguments.setTexture(plane.gpuResourceID, index: index)
      }
    }
    encoder.setRenderPipelineState(pipeline)
    encoder.setArgumentTable(arguments, stages: [.vertex, .fragment])
    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
  }

  // Offscreen callers can suspend until GPU completion. Display-link submissions never wait.
  func render(
    _ picture: VideoPicture, pipelines: VideoPipelines, quality: VideoQuality,
    scaler: SpatialScaler? = nil,
    subtitles: [SubtitleTile], target: any MTLTexture
  ) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      do {
        try draw(
          picture, pipelines: pipelines, quality: quality, scaler: scaler, subtitles: subtitles,
          target: target
        ) { error, _ in
          if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
      } catch { continuation.resume(throwing: error) }
    }
  }

  func draw(
    _ picture: VideoPicture?, pipelines: VideoPipelines, quality: VideoQuality,
    scaler: SpatialScaler? = nil,
    subtitles: [SubtitleTile], target: any MTLTexture, drawable: (any CAMetalDrawable)? = nil,
    viewport: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
    measureGPUTime: Bool = false,
    completion: @escaping @MainActor @Sendable (Error?, Double) -> Void
  ) throws {
    // A copy shares the queue and pipeline cache without borrowing a display slot.
    let slot: FrameSlot
    if drawable == nil {
      slot = try FrameSlot(device: device)
    } else if let available {
      slot = available
    } else {
      preconditionFailure("No available video frame slot")
    }
    try slot.prepare(
      picture, quality: quality, scaler: scaler, tiles: subtitles,
      target: drawable == nil ? target : nil)
    slot.allocator.reset()
    command.beginCommandBuffer(allocator: slot.allocator)
    command.label = drawable == nil ? "Copy Frame" : "Display Frame"
    command.useResidencySet(slot.resources)
    if let drawable { command.useResidencySet(drawable.layer.residencySet) }
    do {
      defer { command.endCommandBuffer() }
      if let scaler, let picture {
        command.useResidencySet(scaler.resources)
        if scaler.lastPicture?.id != picture.id {
          // The quad overwrites every pixel. Avoid a tile clear before the fragment barrier.
          let convert = try encoder(for: scaler.input, label: "Linear SDR", load: .dontCare)
          // The previous submission may still be sampling the shared MetalFX output.
          convert.barrier(
            afterQueueStages: .all, beforeStages: .fragment, visibilityOptions: .device)
          encodePicture(slot, pipeline: scaler.convert, into: convert)
          convert.barrier(
            afterStages: .fragment, beforeQueueStages: .all, visibilityOptions: .device)
          convert.endEncoding()
          scaler.encode(command, picture: picture)
        }
      }
      let encoder = try encoder(for: target, label: "Video and Subtitles", load: .clear)
      if picture != nil {
        if scaler != nil {
          encoder.barrier(
            afterQueueStages: .all, beforeStages: .fragment, visibilityOptions: .device)
        }
        let width = Double(target.width) / viewport.width
        let height = Double(target.height) / viewport.height
        encoder.setViewport(
          MTLViewport(
            originX: -width * viewport.minX, originY: -height * viewport.minY,
            width: width, height: height, znear: 0, zfar: 1))
        encodePicture(
          slot, pipeline: scaler?.composite ?? pipelines.picture, scaled: scaler?.output,
          into: encoder)
        if let buffer = slot.subtitleParameters {
          encoder.pushDebugGroup("Subtitles")
          encoder.setRenderPipelineState(pipelines.subtitles)
          // Draws snapshot bindings. The slot keeps the referenced bytes alive.
          for (index, texture) in slot.subtitleTextures.enumerated() {
            let offset = index * MemoryLayout<SubtitleParameters>.stride
            arguments.setAddress(buffer.gpuAddress + UInt64(offset), index: 0)
            arguments.setTexture(texture.gpuResourceID, index: 0)
            encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
          }
          encoder.popDebugGroup()
        }
      }
      encoder.endEncoding()
    }
    slot.inFlight.store(true, ordering: .releasing)
    let options = MTL4CommitOptions()
    // Release the allocator directly on the feedback queue, even if the UI is busy.
    let completed: @MainActor @Sendable (Error?, Double) -> Void = {
      [self, scaler] error, milliseconds in
      withExtendedLifetime((self, scaler)) {}
      completion(error, milliseconds)
    }
    let needsCompletion = drawable == nil || measureGPUTime
    options.addFeedbackHandler { feedback in
      slot.inFlight.store(false, ordering: .releasing)
      // A successful display submission needs no main-actor work unless the HUD is open.
      let error = feedback.error
      guard needsCompletion || error != nil else { return }
      let elapsed = feedback.gpuEndTime - feedback.gpuStartTime
      Task { @MainActor in
        completed(error, elapsed * 1000)
      }
    }
    if let drawable { queue.waitForDrawable(drawable) }
    queue.commit([command], options: options)
    if let drawable {
      queue.signalDrawable(drawable)
      drawable.present()
    }
  }
}
