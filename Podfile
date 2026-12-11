# Uncomment the next line to define a global platform for your project
 platform :ios, '18.5'

target 'Grim' do
  # Comment the next line if you don't want to use dynamic frameworks
  use_frameworks!

  # Pods for Wz
pod 'MobileVLCKit'
pod 'SwiftSoup'
end

# Pods ship old minimums (MobileVLCKit 9.0, SwiftSoup 13.0); Xcode 27 rejects < 15.0.
post_install do |installer|
  installer.pods_project.targets.each do |t|
    t.build_configurations.each do |c|
      c.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '18.5'
    end
  end
end
