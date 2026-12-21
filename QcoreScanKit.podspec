Pod::Spec.new do |s|
  s.name             = 'QcoreScanKit'
  s.version          = '1.0.0'
  s.summary          = '纯 Objective-C 二维码图片编解码引擎与标准 iOS 扫描页面。'
  s.description      = <<-DESC
QcoreScanKit 提供从 Go qcore 等价迁移的二维码检测/解码核心（geom / imageproc / decoder / detector），并内置 QR Code 生成 API（CGImage / PNG / UIImage），
以及开箱即用的标准扫描页面 QCScannerViewController：相机实时预览、取景框动画、手电筒、
相册选图与相机权限引导。扫描图标随 Pod 独立资源包 QcoreScanKit.bundle 分发并支持 SF Symbols 回退，
遮罩、取景框与扫描线均由代码绘制。
                       DESC
  s.homepage         = 'https://github.com/LL12345911/QcoreScanKit'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = { 'QcoreScanKit' => 'sky12345911@163.com' }
  s.source           = { :git => 'https://github.com/LL12345911/QcoreScanKit.git', :tag => s.version.to_s }

  s.platform         = :ios, '15.0'
  s.requires_arc     = true
  s.module_name      = 'QcoreScanKit'

  # 标准 Pod 库结构：按 Core（纯检测/解码/生成引擎）与 Scanner（标准扫描页）拆分 subspec；
  # 默认同时安装两个 subspec，保持 pod 'QcoreScanKit' 的既有接入方式不变。
  s.default_subspecs = 'Core', 'Scanner'

  s.subspec 'Core' do |core|
    core.source_files = 'QcoreScanKit/Classes/Core/**/*.{h,m}'
    # QCoreScanner.h 仅用于 Swift Package 聚合扫描页公开头；Pod 集成由伞形头 QcoreScanKit.h 负责。
    core.exclude_files = 'QcoreScanKit/Classes/Core/Public/QCoreScanner.h'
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
    core.resource_bundles = {
      'QcoreScanKit_Privacy' => ['QcoreScanKit/PrivacyInfo.xcprivacy']
    }
  end

  s.subspec 'Scanner' do |scanner|
    scanner.source_files = [
      'QcoreScanKit/Classes/QcoreScanKit.h',
      'QcoreScanKit/Classes/Scanner/**/*.{h,m}'
    ]
    scanner.public_header_files = [
      'QcoreScanKit/Classes/QcoreScanKit.h',
      'QcoreScanKit/Classes/Scanner/QCScannerViewController.h',
      'QcoreScanKit/Classes/Scanner/QCScannerOverlayView.h',
      'QcoreScanKit/Classes/Scanner/UIImage+QCQRCode.h'
    ]
    scanner.frameworks = 'UIKit', 'AVFoundation', 'CoreMedia', 'CoreVideo', 'PhotosUI', 'QuartzCore'
    scanner.dependency 'QcoreScanKit/Core'
    # 标准 Pod 资源：图片统一放入独立资源 bundle（QcoreScanKit.bundle），
    # 通过 +[NSBundle bundleForClass:] 定位并按 bundle 读取，避免与宿主同名图片冲突或找图失败。
    # 页面遮罩、四角取景框与扫描线由 CoreGraphics/CAShapeLayer 绘制，不依赖图片。
    scanner.resource_bundles = {
      'QcoreScanKit' => ['QcoreScanKit/Assets/**/*.png']
    }
  end

  s.pod_target_xcconfig = {
    'WARNING_CFLAGS' => '$(inherited) -Wall -Wextra -Wno-unused-parameter'
  }
end
