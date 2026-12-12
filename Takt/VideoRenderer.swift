// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreVideo
import Metal
import QuartzCore

@MainActor
final class VideoRenderer {
  private static var sharedPipelines: VideoPipelines?
  private let pipelines: VideoPipelines
  var device: any MTLDevice { pipelines.device }

  private let queue: any MTL4CommandQueue
  private let allocator: any MTL4CommandAllocator
  private let command: any MTL4CommandBuffer
  private(set) var isDrawing = false
  private let arguments: any MTL4ArgumentTable
  private let resources: any MTLResidencySet
  private let parameters: any MTLBuffer
  private var planes: [any MTLTexture] = []
  private var subtitleTextures: [any MTLTexture] = []
  private var subtitleParameters: (any MTLBuffer)?

  init() throws {
    let pipelines = try Self.sharedPipelines ?? VideoPipelines()
    Self.sharedPipelines = pipelines
    self.pipelines = pipelines
    let device = pipelines.device
    guard let queue = device.makeMTL4CommandQueue(),
      let allocator = device.makeCommandAllocator(), let command = device.makeCommandBuffer(),
      let buffer = device.makeBuffer(
        length: MemoryLayout<PictureParameters>.stride, options: .storageModeShared)
    else { throw PlaybackError("Could not start the Metal display.") }
    self.queue = queue
    self.allocator = allocator
    self.command = command
    parameters = buffer
    let table = MTL4ArgumentTableDescriptor()
    table.maxBufferBindCount = 1
    table.maxTextureBindCount = 2
    arguments = try device.makeArgumentTable(descriptor: table)
    resources = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    resources.addAllocation(parameters)
  }

  private func makePlanes(for picture: VideoPicture) throws -> [any MTLTexture] {
    let image = picture.image
    let planes = image.planeProperties
    guard planes.count == 2 else { throw PlaybackError("Expected luma and chroma planes.") }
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
          throw PlaybackError("Could not read a video texture.")
        }
        textures.append(texture)
      }
    }
    guard !textures.isEmpty
    else { throw PlaybackError("The video frame has no displayable pixel surface.") }
    return textures
  }

  private func updatePicture(_ picture: VideoPicture?) throws {
    for plane in planes { resources.removeAllocation(plane) }
    planes = try picture.map(makePlanes) ?? []
    guard let picture else { return }
    for plane in planes { resources.addAllocation(plane) }
    let values = PictureParameters(
      vertices: picture.vertices, range: picture.sampleRange,
      lumaCoefficients: picture.matrix.coefficients, chromaOffset: picture.chromaOffset,
      transfer: picture.hdr?.transfer ?? VideoTransferSDR, primaries: picture.hdrPrimaries)
    parameters.contents().storeBytes(of: values, as: PictureParameters.self)
  }

  private func updateSubtitles(_ tiles: [SubtitleTile], transfer: VideoTransfer) throws {
    // The previous draw has finished. Reuse matching allocations for animated captions.
    while subtitleTextures.count > tiles.count {
      resources.removeAllocation(subtitleTextures.removeLast())
    }
    let stride = MemoryLayout<SubtitleParameters>.stride
    let length = tiles.count * stride
    if let buffer = subtitleParameters, buffer.length != length {
      resources.removeAllocation(buffer)
      subtitleParameters = nil
    }
    guard !tiles.isEmpty else { return }
    let buffer: any MTLBuffer
    if let subtitleParameters {
      buffer = subtitleParameters
    } else {
      guard let allocated = device.makeBuffer(length: length, options: .storageModeShared) else {
        throw PlaybackError("Could not allocate subtitle parameters.")
      }
      resources.addAllocation(allocated)
      subtitleParameters = allocated
      buffer = allocated
    }
    for (index, tile) in tiles.enumerated() {
      let texture = try subtitleTexture(for: tile, at: index)
      tile.bytes.withUnsafeBytes {
        texture.replace(
          region: MTLRegionMake2D(0, 0, tile.width, tile.height), mipmapLevel: 0,
          withBytes: $0.baseAddress!, bytesPerRow: tile.width * (tile.tint == nil ? 4 : 1))
      }
      let values = SubtitleParameters(
        bounds: SIMD4(
          Float(tile.bounds.minX), Float(tile.bounds.minY), Float(tile.bounds.width),
          Float(tile.bounds.height)),
        tint: tile.tint ?? [0, 0, 0, -1], transfer: transfer)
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
      throw PlaybackError("Could not allocate a subtitle texture.")
    }
    if index < subtitleTextures.count {
      resources.removeAllocation(subtitleTextures[index])
      subtitleTextures[index] = texture
    } else {
      subtitleTextures.append(texture)
    }
    resources.addAllocation(texture)
    return texture
  }

  func draw(
    _ picture: VideoPicture?, newPicture: Bool, subtitles: [SubtitleTile]?,
    drawable: any CAMetalDrawable, layer: CAMetalLayer, visibleRect: CGRect,
    completion: @escaping @MainActor @Sendable (String?) -> Void
  ) throws {
    if newPicture { try updatePicture(picture) }
    if let subtitles {
      try updateSubtitles(subtitles, transfer: picture?.hdr?.transfer ?? VideoTransferSDR)
    }
    let target = drawable.texture
    let format = target.pixelFormat
    let picturePipeline = try pipelines.pipeline(for: .picture, format: format)
    let subtitlePipeline =
      subtitleParameters == nil ? nil : try pipelines.pipeline(for: .subtitle, format: format)
    resources.commit()
    let pass = MTL4RenderPassDescriptor()
    pass.colorAttachments[0].texture = target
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
      // Scale the video and authored subtitle coordinates together. The drawable stays window-sized.
      let width = Double(target.width) / visibleRect.width
      let height = Double(target.height) / visibleRect.height
      encoder.setViewport(
        MTLViewport(
          originX: -width * visibleRect.minX, originY: -height * visibleRect.minY,
          width: width, height: height, znear: 0, zfar: 1))
      arguments.setAddress(parameters.gpuAddress, index: 0)
      for (index, plane) in planes.enumerated() {
        arguments.setTexture(plane.gpuResourceID, index: index)
      }
      encoder.setRenderPipelineState(picturePipeline)
      encoder.setArgumentTable(arguments, stages: [.vertex, .fragment])
      encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
      if let subtitleParameters, let subtitlePipeline {
        encoder.setRenderPipelineState(subtitlePipeline)
        // Each draw snapshots the table. Its parameter bytes stay resident until completion.
        for (index, texture) in subtitleTextures.enumerated() {
          let offset = index * MemoryLayout<SubtitleParameters>.stride
          arguments.setAddress(subtitleParameters.gpuAddress + UInt64(offset), index: 0)
          arguments.setTexture(texture.gpuResourceID, index: 0)
          encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
      }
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
        completion(message)
      }
    }
    queue.waitForDrawable(drawable)
    queue.commit([command], options: options)
    queue.signalDrawable(drawable)
    drawable.present()
  }
}

/// Pipelines depend on the device and drawable format. Windows share them across files.
@MainActor
private final class VideoPipelines {
  enum Pass: String { case picture, subtitle }

  let device: any MTLDevice
  private let compiler: any MTL4Compiler
  private let library: any MTLLibrary
  private var states: [Pass: [MTLPixelFormat: any MTLRenderPipelineState]] = [:]

  init() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary()
    else { throw PlaybackError("Could not load the Metal video shaders.") }
    self.device = device
    self.library = library
    compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
  }

  func pipeline(for pass: Pass, format: MTLPixelFormat) throws
    -> any MTLRenderPipelineState
  {
    if let cached = states[pass]?[format] { return cached }
    func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
      let descriptor = MTL4LibraryFunctionDescriptor()
      descriptor.library = library
      descriptor.name = name
      return descriptor
    }
    let descriptor = MTL4RenderPipelineDescriptor()
    descriptor.vertexFunctionDescriptor = function(pass.rawValue + "Vertex")
    descriptor.fragmentFunctionDescriptor = function(pass.rawValue + "Fragment")
    descriptor.colorAttachments[0].pixelFormat = format
    if pass == .subtitle {
      let attachment = descriptor.colorAttachments[0]!
      attachment.blendingState = .enabled
      attachment.sourceRGBBlendFactor = .sourceAlpha
      attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
      attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }
    let pipeline = try compiler.makeRenderPipelineState(
      descriptor: descriptor, compilerTaskOptions: nil)
    states[pass, default: [:]][format] = pipeline
    return pipeline
  }
}
