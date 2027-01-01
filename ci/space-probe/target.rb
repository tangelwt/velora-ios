require 'xcodeproj'
project = Xcodeproj::Project.open('Velora.xcodeproj')
app = project.targets.find { |t| t.name == 'Velora' }
target = project.new_target(:ui_test_bundle, 'SpaceWalk', :ios, '17.0')
target.add_dependency(app)
target.build_configurations.each do |bc|
  bc.build_settings['GENERATE_INFOPLIST_FILE'] = 'YES'
  bc.build_settings['TEST_TARGET_NAME'] = 'Velora'
  bc.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'black.velora.spaceWalk'
  bc.build_settings['SWIFT_VERSION'] = '5.0'
end
group = project.main_group.new_group('SpaceWalk')
target.source_build_phase.add_file_reference(group.new_file('ci/space-probe/Walk.swift'))
target.resources_build_phase.add_file_reference(group.new_file('ci/space-probe/data/matrix.json'))
Dir['ci/space-probe/data/probe-*.json','ci/space-probe/data/frame-*.jpg'].each { |f| app.resources_build_phase.add_file_reference(group.new_file(f)) }
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(app)
scheme.set_launch_target(app)
scheme.add_test_target(target)
scheme.save_as(project.path, 'SpaceWalk', true)
