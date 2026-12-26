# SPDX-License-Identifier: MIT

Pod::Spec.new do |s|
  s.name          = 'Amphora'
  s.version       = '0.1.0'
  s.summary       = 'Resumable, backgroundable, storage-aware uploads of very large files'
  s.license       = 'MIT'
  s.homepage      = 'https://github.com/danieldekerlegand/amphora'
  s.author        = 'Daniel DeKerlegand'
  s.source        = { :git => 'https://github.com/danieldekerlegand/amphora.git', :tag => s.version.to_s }

  s.platforms     = { :ios => '15.0' }
  s.swift_version = '5.9'
  s.source_files  = 'Sources/Amphora/**/*.swift'
  s.library       = 'sqlite3'
end
