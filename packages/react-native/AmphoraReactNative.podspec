# SPDX-License-Identifier: MIT

require 'json'
package = JSON.parse(File.read(File.join(__dir__, 'package.json')))

Pod::Spec.new do |s|
  s.name         = 'AmphoraReactNative'
  s.version      = package['version']
  s.summary      = package['description']
  s.license      = package['license']
  s.homepage     = 'https://github.com/danieldekerlegand/amphora'
  s.author       = 'Daniel DeKerlegand'
  s.source       = { :git => 'https://github.com/danieldekerlegand/amphora.git', :tag => s.version.to_s }

  s.platforms    = { :ios => '15.1' }
  s.swift_version = '5.9'
  s.source_files = 'ios/**/*.{h,m,mm,swift}'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }

  # Nothing is published yet, so a host names the pod's path in its Podfile. See README.md.
  s.dependency 'Amphora', s.version.to_s
  install_modules_dependencies(s)
end
