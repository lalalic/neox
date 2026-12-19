# CocoaPods dependencies are mandatory for the default React Native app build.
project_root = File.join(__dir__, 'mobile')
ENV['PROJECT_ROOT'] = project_root
ENV['EX_UPDATES_CUSTOM_INIT'] = '1'
ENV['EX_UPDATES_NATIVE_DEBUG'] = '1'
require File.join(project_root, 'node_modules/expo/scripts/autolinking')
require File.join(project_root, 'node_modules/react-native/scripts/react_native_pods')
# React Native's upstream post-install helper scans every Info.plist under
# the Xcode project root, including NeoY's unrelated macOS app. The iOS
# app already declares this setting in its tracked plist; verify only it.
module NeoxNewArchitecturePlist
  def set_RCTNewArchEnabled_in_info_plist(_installer, enabled)
    info = Xcodeproj::Plist.read_from_path(File.join(__dir__, 'Neox/Info.plist'))
    unless info['RCTNewArchEnabled'] == enabled
      raise "Neox/Info.plist must match React Native's New Architecture requirement"
    end
  end
end
NewArchitectureHelper.singleton_class.prepend(NeoxNewArchitecturePlist)
platform :ios, '18.0'
project 'Neox.xcodeproj'
install! 'cocoapods', :deterministic_uuids => false
prepare_react_native_project!
target 'NeoxApp' do
  use_expo_modules!({ projectRoot: project_root })
  config = use_native_modules!([
    'node', File.join(project_root, 'node_modules/expo-modules-autolinking/bin/expo-modules-autolinking.js'),
    'react-native-config', '--json', '--platform', 'ios',
    '--project-root', project_root, '--source-dir', __dir__
  ])
  use_react_native!(:path => config[:reactNativePath], :hermes_enabled => true,
                    :app_path => project_root, :privacy_file_aggregation_enabled => true)
  post_install do |installer|
    react_native_post_install(installer, config[:reactNativePath], :mac_catalyst_enabled => false)
  end
end
