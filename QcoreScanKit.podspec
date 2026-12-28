Pod::Spec.new do |s|
  s.name             = 'QcoreScanKit'
  s.version          = '1.0.0'
  s.summary          = '纯 Objective-C 二维码/一维码/PDF417 等编解码与图片生成引擎及标准 iOS 扫描页面。'
  s.description      = <<-DESC
QcoreScanKit 提供从 Go qcore 等价迁移的二维码检测/解码核心（geom / imageproc / decoder / detector），并内置 QR Code、一维码与 PDF417 / Data Matrix / Aztec 图片生成 API（CGImage / PNG），同时提供与 QR 核心解耦的一维码模块（EAN-13 / UPC-A / Code 128 / Code 39 / ITF / Codabar，可单独作为 QcoreScanKit/OneD 子模块导入），
以及开箱即用的标准扫描页面 QCScannerViewController：相机实时预览、取景框动画、手电筒、
相册选图与相机权限引导。扫描图标与隐私清单统一放入 Pod 资源包 QcoreScanKit.bundle，图标加载支持 SF Symbols 回退，
遮罩、取景框与扫描线均由代码绘制。
                       DESC
  s.homepage         = 'https://github.com/LL12345911/QcoreScanKit'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = { 'QcoreScanKit' => 'sky12345911@163.com' }
  s.source           = { :git => 'https://github.com/LL12345911/QcoreScanKit.git', :tag => s.version.to_s }

  s.platform         = :ios, '15.0'
  s.requires_arc     = true
  s.module_name      = 'QcoreScanKit'

  # 标准 Pod 库结构：按 Core（QR 检测/解码/生成）、OneD / TwoD（独立码制模块）与扫描页拆分 subspec；
  # Scanner 仅依赖 Core；OneDScanner / TwoDScanner 分别依赖 Scanner + OneD / TwoD，按需引入。
  # 默认安装完整模块与全量扫描页，保持 pod 'QcoreScanKit' 的既有接入方式不变。
  s.default_subspecs = 'Core', 'OneD', 'TwoD', 'Scanner', 'OneDScanner', 'TwoDScanner'

  s.subspec 'Core' do |core|
    core.source_files = 'QcoreScanKit/Classes/Core/**/*.{h,m}'
    # QCoreScanner.h 仅用于 Swift Package 聚合扫描页公开头；Pod 集成由伞形头 QcoreScanKit.h 负责。
    core.exclude_files = [
      'QcoreScanKit/Classes/Core/Public/QCoreScanner.h',
      'QcoreScanKit/Classes/Core/Public/QC1D.h',
      'QcoreScanKit/Classes/Core/OneD/**/*',
      'QcoreScanKit/Classes/Core/TwoD/**/*',
      'QcoreScanKit/Classes/Core/MaxiCode/**/*',
      'QcoreScanKit/Classes/Core/Watermark/**/*'
    ]
    core.public_header_files = [
      'QcoreScanKit/Classes/Core/Public/QCore.h',
      'QcoreScanKit/Classes/Core/Public/QCQR.h',
      'QcoreScanKit/Classes/Core/Public/QCQRCodec.h',
      'QcoreScanKit/Classes/Core/Geom/QCGeom.h',
      'QcoreScanKit/Classes/Core/Geom/QCGeomCurve.h',
      'QcoreScanKit/Classes/Core/ImageProc/QCImage.h',
      'QcoreScanKit/Classes/Core/ImageProc/QCImageProc.h',
      'QcoreScanKit/Classes/Core/Decoder/QCDecoder.h',
      'QcoreScanKit/Classes/Core/Detector/QCDetector.h'
    ]
    core.frameworks = 'Foundation', 'CoreGraphics', 'ImageIO', 'Accelerate'
    # 统一资源包：隐私清单与扫描页图片一起打进 QcoreScanKit.bundle，避免额外生成独立隐私资源包。
    core.resource_bundles = {
      'QcoreScanKit' => [
        'QcoreScanKit/PrivacyInfo.xcprivacy',
        'QcoreScanKit/Assets/**/*.png'
      ]
    }
  end

  # 一维码模块：与 QR 核心解耦，可单独 pod 'QcoreScanKit/OneD' 导入其他项目。
  s.subspec 'OneD' do |one|
    one.source_files = [
      'QcoreScanKit/Classes/Core/OneD/**/*.{h,m}'
    ]
    one.public_header_files = [
      'QcoreScanKit/Classes/Core/OneD/QC1D.h'
    ]
    one.frameworks = 'Foundation', 'CoreGraphics', 'ImageIO'
  end

  # 二维码模块（PDF417 / Data Matrix / Aztec）：独立于 QR 与 OneD，可单独 pod 'QcoreScanKit/TwoD' 导入。
  s.subspec 'TwoD' do |two|
    two.source_files = [
      'QcoreScanKit/Classes/Core/TwoD/**/*.{h,m}'
    ]
    two.public_header_files = [
      'QcoreScanKit/Classes/Core/TwoD/QC2D.h'
    ]
    two.frameworks = 'Foundation', 'CoreGraphics', 'Vision', 'CoreImage', 'ImageIO'
  end

  # 可选 MaxiCode 模块（ISO/IEC 16023）：独立生成 / 识别 API 与独立扫描页，不进入默认 subspec。
  s.subspec 'MaxiCode' do |maxicode|
    maxicode.source_files = [
      'QcoreScanKit/Classes/Core/MaxiCode/**/*.{h,m}',
      'QcoreScanKit/Classes/Scanner/QCMaxiCodeScannerViewController.{h,m}'
    ]
    maxicode.public_header_files = [
      'QcoreScanKit/Classes/Core/MaxiCode/QCMaxiCode.h',
      'QcoreScanKit/Classes/Scanner/QCMaxiCodeScannerViewController.h'
    ]
    maxicode.frameworks = 'Foundation', 'CoreGraphics', 'ImageIO', 'UIKit', 'AVFoundation',
                          'CoreMedia', 'CoreVideo', 'PhotosUI', 'QuartzCore'
    maxicode.dependency 'QcoreScanKit/Scanner'
  end

  # 可选隐藏式数字水印模块：独立生成 / 提取 API 与独立页面，不进入默认 subspec。
  s.subspec 'Watermark' do |watermark|
    watermark.source_files = [
      'QcoreScanKit/Classes/Core/Watermark/**/*.{h,m}',
      'QcoreScanKit/Classes/Scanner/QCWatermarkViewController.{h,m}'
    ]
    watermark.public_header_files = [
      'QcoreScanKit/Classes/Core/Watermark/QCWatermark.h',
      'QcoreScanKit/Classes/Core/Watermark/QCBlindWatermark.h',
      'QcoreScanKit/Classes/Core/Watermark/QCBlindWatermarkAttack.h',
      'QcoreScanKit/Classes/Core/Watermark/QCBlindWatermarkRecovery.h',
      'QcoreScanKit/Classes/Scanner/QCWatermarkViewController.h'
    ]
    watermark.frameworks = 'Foundation', 'CoreGraphics', 'ImageIO', 'UIKit', 'PhotosUI', 'AVFoundation'
  end

  s.subspec 'Scanner' do |scanner|
    scanner.source_files = [
      'QcoreScanKit/Classes/QcoreScanKit.h',
      'QcoreScanKit/Classes/Scanner/**/*.{h,m}'
    ]
    scanner.exclude_files = [
      'QcoreScanKit/Classes/Scanner/QC1DScannerViewController.{h,m}',
      'QcoreScanKit/Classes/Scanner/QC2DScannerViewController.{h,m}',
      'QcoreScanKit/Classes/Scanner/QCMaxiCodeScannerViewController.{h,m}',
      'QcoreScanKit/Classes/Scanner/QCWatermarkViewController.{h,m}',
      'QcoreScanKit/Classes/Scanner/QCMixedScannerViewController.{h,m}'
    ]
    scanner.public_header_files = [
      'QcoreScanKit/Classes/QcoreScanKit.h',
      'QcoreScanKit/Classes/Scanner/QCScannerViewController.h',
      'QcoreScanKit/Classes/Scanner/QCScannerOverlayView.h',
      'QcoreScanKit/Classes/Scanner/UIImage+QCQRCode.h'
    ]
    scanner.frameworks = 'UIKit', 'AVFoundation', 'CoreMedia', 'CoreVideo', 'PhotosUI', 'QuartzCore'
    scanner.dependency 'QcoreScanKit/Core'
    # 标准 Pod 资源已由 Core subspec 统一打包至 QcoreScanKit.bundle（含图片与隐私清单），
    # 通过 +[NSBundle bundleForClass:] 定位并按 bundle 读取，避免与宿主同名图片冲突或找图失败。
    # 页面遮罩、四角取景框与扫描线由 CoreGraphics/CAShapeLayer 绘制，不依赖图片。
  end

  # 一维码独立扫描页：按需引入，自动带入 Scanner 与 OneD，不影响仅使用 QR 的宿主。
  s.subspec 'OneDScanner' do |one_scanner|
    one_scanner.source_files = [
      'QcoreScanKit/Classes/Scanner/QC1DScannerViewController.{h,m}'
    ]
    one_scanner.public_header_files = [
      'QcoreScanKit/Classes/Scanner/QC1DScannerViewController.h'
    ]
    one_scanner.frameworks = 'UIKit', 'AVFoundation', 'CoreMedia', 'CoreVideo', 'PhotosUI', 'QuartzCore'
    one_scanner.dependency 'QcoreScanKit/Scanner'
    one_scanner.dependency 'QcoreScanKit/OneD'
  end

  # 二维矩阵码独立扫描页：按需引入，自动带入 Scanner 与 TwoD，不影响仅使用 QR 的宿主。
  s.subspec 'TwoDScanner' do |two_scanner|
    two_scanner.source_files = [
      'QcoreScanKit/Classes/Scanner/QC2DScannerViewController.{h,m}'
    ]
    two_scanner.public_header_files = [
      'QcoreScanKit/Classes/Scanner/QC2DScannerViewController.h'
    ]
    two_scanner.frameworks = 'UIKit', 'AVFoundation', 'CoreMedia', 'CoreVideo', 'PhotosUI', 'QuartzCore'
    two_scanner.dependency 'QcoreScanKit/Scanner'
    two_scanner.dependency 'QcoreScanKit/TwoD'
  end

  # 可选 Apple 原生视觉模块：仅依赖系统 Vision / CoreImage / CoreVideo / ARKit / UIKit，
  # 不引入任何第三方 SDK，不进入默认 subspec。
  s.subspec 'NativeVision' do |native_vision|
    native_vision.source_files = [
      'QcoreScanKit/Classes/NativeVision/**/*.{h,m}'
    ]
    native_vision.public_header_files = [
      'QcoreScanKit/Classes/NativeVision/*.h'
    ]
    native_vision.frameworks = 'Foundation', 'CoreGraphics', 'CoreImage', 'CoreVideo', 'Vision', 'ARKit', 'UIKit'
    native_vision.dependency 'QcoreScanKit/Core'
  end

  # 混合扫码页：单页相机 / 相册识别全部支持码类，按需引入，不进入默认 subspec，
  # 也不回写进 Scanner，避免仅装 Core + Scanner 的宿主被迫带入 OneD / TwoD / MaxiCode / Watermark。
  s.subspec 'MixedScanner' do |mixed|
    mixed.source_files = [
      'QcoreScanKit/Classes/Scanner/QCMixedScannerViewController.{h,m}'
    ]
    mixed.public_header_files = [
      'QcoreScanKit/Classes/Scanner/QCMixedScannerViewController.h'
    ]
    mixed.frameworks = 'UIKit', 'AVFoundation', 'CoreMedia', 'CoreVideo', 'PhotosUI', 'QuartzCore'
    mixed.dependency 'QcoreScanKit/Scanner'
    mixed.dependency 'QcoreScanKit/OneD'
    mixed.dependency 'QcoreScanKit/TwoD'
    mixed.dependency 'QcoreScanKit/MaxiCode'
    mixed.dependency 'QcoreScanKit/Watermark'
  end

  s.pod_target_xcconfig = {
    'WARNING_CFLAGS' => '$(inherited) -Wall -Wextra -Wno-unused-parameter'
  }
end
