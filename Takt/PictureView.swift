// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreVideo
import MetalKit
import SwiftUI

struct PictureView: NSViewRepresentable {
  let renderer: PictureRenderer

  func makeNSView(context: Context) -> MTKView {
    let view = MTKView(frame: .zero, device: renderer.device)
    view.colorPixelFormat = .bgra8Unorm
    view.colorspace = renderer.picture.image.colorSpace ?? CGColorSpace(name: CGColorSpace.itur_709)
    view.clearColor = MTLClearColorMake(0, 0, 0, 1)
    view.isPaused = true
    view.enableSetNeedsDisplay = true
    view.delegate = renderer
    return view
  }

  func updateNSView(_ view: MTKView, context: Context) {}
}

@MainActor
final class PictureRenderer: NSObject, MTKViewDelegate {
  let picture: FirstPicture
  let device: any MTLDevice
  private let queue: any MTL4CommandQueue
  private let allocator: any MTL4CommandAllocator
  private let command: any MTL4CommandBuffer
  private var drawing = false
  private var needsRedraw = false
  private let pipeline: any MTLRenderPipelineState
  private let arguments: any MTL4ArgumentTable
  private let resources: any MTLResidencySet
  private let planes: [any MTLTexture]
  private let parameters: any MTLBuffer
  private let onFailure: @MainActor (String) -> Void

  init(_ picture: FirstPicture, onFailure: @escaping @MainActor (String) -> Void) throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeMTL4CommandQueue(),
      let allocator = device.makeCommandAllocator(), let command = device.makeCommandBuffer()
    else { throw PictureError("Could not start the Metal display.") }
    self.device = device
    self.allocator = allocator
    self.command = command
    self.queue = queue
    self.picture = picture
    self.onFailure = onFailure
    pipeline = try Self.makePipeline(device: device)
    planes = try Self.makePlanes(image: picture.image, device: device)

    let full =
      picture.image.pixelFormatType.rawValue == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    let range: SIMD4<Float> =
      full ? [0, 1, 128 / 255, 1] : [16 / 255, 255 / 219, 128 / 255, 255 / 224]
    var values = PictureParameters(
      vertices: picture.vertices, range: range,
      lumaCoefficients: picture.lumaCoefficients, chromaOffset: picture.chromaOffset)
    guard
      let buffer = device.makeBuffer(
        bytes: &values, length: MemoryLayout<PictureParameters>.stride, options: .storageModeShared)
    else { throw PictureError("Could not allocate the picture parameters.") }
    parameters = buffer
    let table = MTL4ArgumentTableDescriptor()
    table.maxBufferBindCount = 1
    table.maxTextureBindCount = 2
    arguments = try device.makeArgumentTable(descriptor: table)
    arguments.setAddress(buffer.gpuAddress, index: 0)
    resources = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    resources.addAllocation(buffer)
    for (index, plane) in planes.enumerated() {
      arguments.setTexture(plane.gpuResourceID, index: index)
      resources.addAllocation(plane)
    }
    resources.commit()
  }

  private static func makePipeline(device: any MTLDevice) throws -> any MTLRenderPipelineState {
    guard let library = device.makeDefaultLibrary() else {
      throw PictureError("Could not load the video shaders.")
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
    let sizes = image.planeProperties.map(\.size)
    guard sizes.count == 2 else { throw PictureError("Expected luma and chroma planes.") }
    var textures: [any MTLTexture] = []
    try image.withUnsafeBackingIOSurfaceIfPresent { surface in
      for (index, size) in sizes.enumerated() {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
          pixelFormat: index == 0 ? .r8Unorm : .rg8Unorm,
          width: size.width, height: size.height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: desc, iosurface: surface, plane: index)
        else {
          throw PictureError("Could not read a video texture.")
        }
        textures.append(texture)
      }
    }
    guard !textures.isEmpty
    else { throw PictureError("The video frame has no displayable pixel surface.") }
    return textures
  }

  func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
    view.needsDisplay = true
  }

  func draw(in view: MTKView) {
    if drawing {
      needsRedraw = true
      return
    }
    guard let layer = view.layer as? CAMetalLayer, let pass = view.currentMTL4RenderPassDescriptor,
      let drawable = view.currentDrawable
    else { return }
    allocator.reset()
    command.beginCommandBuffer(allocator: allocator)
    command.useResidencySet(resources)
    command.useResidencySet(layer.residencySet)
    guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
      command.endCommandBuffer()
      onFailure("Could not draw the video frame.")
      return
    }
    encoder.setRenderPipelineState(pipeline)
    encoder.setArgumentTable(arguments, stages: [.vertex, .fragment])
    encoder.drawPrimitives(primitiveType: .triangleStrip, vertexStart: 0, vertexCount: 4)
    encoder.endEncoding()
    command.endCommandBuffer()

    drawing = true
    let options = MTL4CommitOptions()
    // Retain the picture, textures and allocator until the GPU finishes this submission.
    options.addFeedbackHandler { [self, weak view] feedback in
      let message = feedback.error?.localizedDescription
      Task { @MainActor in
        drawing = false
        if let message {
          onFailure(message)
        } else if needsRedraw {
          needsRedraw = false
          view?.needsDisplay = true
        }
      }
    }
    queue.waitForDrawable(drawable)
    queue.commit([command], options: options)
    queue.signalDrawable(drawable)
    drawable.present()
  }
}
