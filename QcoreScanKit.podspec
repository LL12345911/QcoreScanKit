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
  s.homepage         = 'https://github.com/your-org/QcoreScanKit'
  s.license          = { :type => 'MIT', :file => 'LICENSE' }
  s.author           = { 'QcoreScanKit' => 'dev@example.com' }
  s.source           = { :git => 'https://github.com/your-org/QcoreScanKit.git', :tag => s.version.to_s }

  s.platform         = :ios, '15.0'
  s.requires_arc     = true
  s.module_name      = 'QcoreScanKit'

  # 标准 Pod 库结构：QcoreScanKit/Classes 下集中存放全部源码。
  s.source_files     = 'QcoreScanKit/Classes/**/*.{h,m}'

  # 公开头文件：核心公共 API、扫描页面与伞形头。其余内部头文件由 CocoaPods 作为私有头处理。
  s.public_header_files = [
    'QcoreScanKit/Classes/QcoreScanKit.h',
    'QcoreScanKit/Classes/Core/Public/QCore.h',
    'QcoreScanKit/Classes/Core/Public/QCQR.h',
    'QcoreScanKit/Classes/Core/Public/QCQRCodec.h',
    'QcoreScanKit/Classes/Core/Geom/QCGeom.h',
    'QcoreScanKit/Classes/Core/Geom/QCGeomCurve.h',
    'QcoreScanKit/Classes/Core/ImageProc/QCImage.h',
    'QcoreScanKit/Classes/Core/ImageProc/QCImageProc.h',
    'QcoreScanKit/Classes/Core/Decoder/QCDecoder.h',
    'QcoreScanKit/Classes/Core/Detector/QCDetector.h',
    'QcoreScanKit/Classes/Scanner/QCScannerViewController.h',
    'QcoreScanKit/Classes/Scanner/QCScannerOverlayView.h',
    'QcoreScanKit/Classes/Scanner/UIImage+QCQRCode.h'
  ]

  # 标准 Pod 资源：图片统一放入独立资源 bundle（QcoreScanKit.bundle），
  # 通过 +[NSBundle bundleForClass:] 定位并按 bundle 读取，避免与宿主同名图片冲突或找图失败。
  # 页面遮罩、四角取景框与扫描线由 CoreGraphics/CAShapeLayer 绘制，不依赖图片。
  s.resource_bundles = {
    'QcoreScanKit' => ['QcoreScanKit/Assets/**/*.png'],
    'QcoreScanKit_Privacy' => ['QcoreScanKit/PrivacyInfo.xcprivacy']
  }

  s.frameworks       = 'Foundation', 'UIKit', 'AVFoundation', 'CoreMedia', 'CoreVideo',
                       'CoreGraphics', 'ImageIO', 'PhotosUI', 'QuartzCore', 'Accelerate'

  s.pod_target_xcconfig = {
    'WARNING_CFLAGS' => '$(inherited) -Wall -Wextra -Wno-unused-parameter'
  }
end
