# Used only by the experimental Expo-enabled build, never by the Swift-only path.
project_root = File.join(__dir__, 'mobile')
ENV['PROJECT_ROOT'] = project_root
ENV['EX_UPDATES_CUSTOM_INIT'] = '1'
ENV['EX_UPDATES_NATIVE_DEBUG'] = '1'
require File.join(project_root, 'node_modules/expo/scripts/autolinking')
require File.join(project_root, 'node_modules/react-native/scripts/react_native_pods')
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
