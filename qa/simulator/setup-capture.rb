project_path = 'Velora.xcodeproj'
project = Xcodeproj::Project.open(project_path)
app = project.targets.find { |target| target.name == 'Velora' }
abort 'Velora app target not found' unless app

tests = project.new_target(:ui_test_bundle, 'VeloraCaptureUITests', :ios, '17.0')
tests.add_dependency(app)
tests.source_build_phase.add_file_reference(project.main_group.new_file('qa/simulator/VeloraCaptureTests.swift'))
tests.build_configurations.each do |configuration|
  configuration.build_settings.merge!(
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'PRODUCT_BUNDLE_IDENTIFIER' => 'black.velora.capture.tests',
    'SWIFT_VERSION' => '5.0',
    'TARGETED_DEVICE_FAMILY' => '1',
    'TEST_TARGET_NAME' => app.name
  )
end
project.root_object.attributes['TargetAttributes'] ||= {}
project.root_object.attributes['TargetAttributes'][tests.uuid] = { 'TestTargetID' => app.uuid }
project.save

scheme = Xcodeproj::XCScheme.new
scheme.configure_with_targets(app, tests, launch_target: true)
scheme.test_action.build_configuration = 'Debug'
scheme.save_as(project_path, 'VeloraCapture', true)
