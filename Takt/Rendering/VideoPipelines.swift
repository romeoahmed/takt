// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import CoreVideo
import MetalFX

enum VideoQuality: CaseIterable {
  case standard, high, metalFX

  var title: LocalizedStringResource {
    switch self {
    case .standard: LocalizedStringResource("Standard", comment: "Default bilinear video sampling")
    case .high: "High Quality"
    case .metalFX:
      LocalizedStringResource(
        "MetalFX Upscaling", comment: "Video enlargement mode. Keep MetalFX in English.")
    }
  }
}

struct VideoOutput: Equatable {
  private static let bt709 = CGColorSpace(name: CGColorSpace.itur_709)!
  private static let linear2020 = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!

  let format: MTLPixelFormat
  let space: CGColorSpace
  let hdr: HDRPresentation?

  init(_ picture: VideoPicture?) {
    hdr = picture?.hdr
    format = hdr != nil || picture?.isTenBit == true ? .rgba16Float : .bgra8Unorm
    space = hdr == nil ? picture?.image.colorSpace ?? Self.bt709 : Self.linear2020
  }
}

struct VideoPipelines: Sendable {
  let picture: any MTLRenderPipelineState
  let subtitles: any MTLRenderPipelineState
}

// Serialize cold compilation off the main actor and share the results across windows.
actor VideoCompiler {
  private let executor = DispatchSerialQueue(label: "Takt.video-compiler", qos: .userInitiated)
  nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

  @MainActor private static var shared: VideoCompiler?
  @MainActor static func current() throws -> VideoCompiler {
    if let shared { return shared }
    let compiler = try VideoCompiler()
    shared = compiler
    return compiler
  }

  nonisolated let device: any MTLDevice
  private let compiler: any MTL4Compiler
  private let library: any MTLLibrary
  private enum Pass: Hashable {
    case picture(UInt32)
    case subtitle, scaled
  }
  private var states: [Pass: [MTLPixelFormat: any MTLRenderPipelineState]] = [:]

  private init() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let library = device.makeDefaultLibrary()
    else { throw PlaybackError.video("Could not load the Metal video shaders.") }
    self.device = device
    self.library = library
    compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
  }

  func pipelines(for output: VideoOutput) throws -> VideoPipelines {
    let transfer = output.hdr?.transfer ?? VideoTransferSDR
    return try VideoPipelines(
      picture: pipeline(.picture(transfer.rawValue), output.format),
      subtitles: pipeline(.subtitle, output.format))
  }

  func makeScaler(_ size: SpatialScaler.Configuration) throws
    -> sending SpatialScaler?
  {
    guard MTLFXSpatialScalerDescriptor.supportsMetal4FX(device) else { return nil }
    return try SpatialScaler(
      size, device: device, compiler: compiler,
      convert: pipeline(.picture(VideoTransferSDR.rawValue), .rgba16Float),
      composite: pipeline(.scaled, size.format))
  }

  private func pipeline(_ pass: Pass, _ format: MTLPixelFormat) throws -> any MTLRenderPipelineState
  {
    if let cached = states[pass]?[format] { return cached }
    func function(_ name: String) -> MTL4LibraryFunctionDescriptor {
      let descriptor = MTL4LibraryFunctionDescriptor()
      descriptor.library = library
      descriptor.name = name
      return descriptor
    }
    let descriptor = MTL4RenderPipelineDescriptor()
    descriptor.colorAttachments[0].pixelFormat = format
    switch pass {
    case .picture(var transfer):
      let constants = MTLFunctionConstantValues()
      constants.setConstantValue(&transfer, type: .uint, index: 0)
      let fragment = MTL4SpecializedFunctionDescriptor()
      fragment.functionDescriptor = function("pictureFragment")
      fragment.constantValues = constants
      descriptor.vertexFunctionDescriptor = function("pictureVertex")
      descriptor.fragmentFunctionDescriptor = fragment
    case .scaled:
      descriptor.vertexFunctionDescriptor = function("scaledVertex")
      descriptor.fragmentFunctionDescriptor = function("scaledFragment")
    case .subtitle:
      descriptor.vertexFunctionDescriptor = function("subtitleVertex")
      descriptor.fragmentFunctionDescriptor = function("subtitleFragment")
      let attachment = descriptor.colorAttachments[0]!
      attachment.blendingState = .enabled
      attachment.sourceRGBBlendFactor = .sourceAlpha
      attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
      attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    }
    let state = try compiler.makeRenderPipelineState(
      descriptor: descriptor, compilerTaskOptions: nil)
    states[pass, default: [:]][format] = state
    return state
  }
}

/// One input/output pair per window. The conversion and final draw synchronize reuse on the same queue.
final class SpatialScaler {
  struct Configuration: Equatable {
    let input: CGSize
    let output: CGSize
    let curve: ScalerTransfer
    let format: MTLPixelFormat

    init?(picture: VideoPicture, output video: VideoOutput, target: CGSize) {
      // Do not feed scene-linear HLG or extended PQ highlights through MetalFX's HDR compression.
      guard picture.hdr == nil else { return nil }
      // The conversion pass discards its initial contents, so the quad must cover the target.
      let transform = picture.transform
      guard (transform.b == 0 && transform.c == 0) || (transform.a == 0 && transform.d == 0) else {
        return nil
      }
      format = video.format
      let space = video.space
      if space.name == CGColorSpace.itur_709 || space.name == CGColorSpace.coreMedia709 {
        curve = ScalerTransferBT709
      } else if space.name == CGColorSpace.sRGB {
        curve = ScalerTransferSRGB
      } else {
        return nil
      }
      let source = picture.displaySize
      input = CGSize(width: source.width.rounded(), height: source.height.rounded())
      // Bound intermediate textures by the drawable, even when zooming into a small crop.
      let factor = min(target.width / source.width, target.height / source.height)
      output = CGSize(
        width: (source.width * factor).rounded(), height: (source.height * factor).rounded())
      guard input.width > 0, input.height > 0, output.width > input.width,
        output.height > input.height
      else { return nil }
    }
  }

  let configuration: Configuration
  let input: any MTLTexture
  let output: any MTLTexture
  let effect: any MTL4FXSpatialScaler
  let convert: any MTLRenderPipelineState
  let composite: any MTLRenderPipelineState
  let resources: any MTLResidencySet
  private(set) var lastPicture: VideoPicture?

  fileprivate init?(
    _ size: Configuration, device: any MTLDevice, compiler: any MTL4Compiler,
    convert: any MTLRenderPipelineState, composite: any MTLRenderPipelineState
  ) throws {
    let descriptor = MTLFXSpatialScalerDescriptor()
    descriptor.inputWidth = Int(size.input.width)
    descriptor.inputHeight = Int(size.input.height)
    descriptor.outputWidth = Int(size.output.width)
    descriptor.outputHeight = Int(size.output.height)
    descriptor.colorTextureFormat = .rgba16Float
    descriptor.outputTextureFormat = .rgba16Float
    descriptor.colorProcessingMode = .linear
    guard let effect = descriptor.makeSpatialScaler(device: device, compiler: compiler) else {
      return nil
    }
    func texture(_ size: CGSize, _ usage: MTLTextureUsage) -> (any MTLTexture)? {
      let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba16Float,
        width: Int(size.width), height: Int(size.height), mipmapped: false)
      desc.usage = usage
      desc.storageMode = .private
      return device.makeTexture(descriptor: desc)
    }
    guard let input = texture(size.input, effect.colorTextureUsage.union(.renderTarget)),
      let output = texture(size.output, effect.outputTextureUsage.union(.shaderRead))
    else { return nil }
    configuration = size
    self.input = input
    self.output = output
    self.convert = convert
    self.composite = composite
    self.effect = effect
    effect.colorTexture = input
    effect.outputTexture = output
    effect.inputContentWidth = input.width
    effect.inputContentHeight = input.height
    resources = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
    resources.addAllocation(input)
    resources.addAllocation(output)
    resources.commit()
  }

  func encode(_ command: any MTL4CommandBuffer, picture: VideoPicture) {
    command.pushDebugGroup("MetalFX Spatial")
    effect.encode(commandBuffer: command)
    command.popDebugGroup()
    lastPicture = picture
  }
}
