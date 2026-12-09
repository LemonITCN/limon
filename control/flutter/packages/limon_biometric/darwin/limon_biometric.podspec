Pod::Spec.new do |s|
  s.name             = 'limon_biometric'
  s.version          = '0.1.0'
  s.summary          = 'Limon 生物识别解锁密钥（Secure Enclave P-256）'
  s.homepage         = 'https://lemonit.cn'
  s.license          = { :type => 'MIT' }
  s.author           = { 'LemonIT' => 'dev@lemonit.cn' }
  s.source           = { :path => '.' }
  s.source_files     = 'limon_biometric/Sources/limon_biometric/**/*.swift'
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'
  s.swift_version    = '5.0'
end
