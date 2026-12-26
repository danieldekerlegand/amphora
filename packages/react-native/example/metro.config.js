const path = require('node:path');
const { getDefaultConfig, mergeConfig } = require('@react-native/metro-config');

// The package is a link to the folder above, which has a React Native of its own for its type check. The app
// must load only one.
const library = path.resolve(__dirname, '..');
const own = path.resolve(library, 'node_modules').replace(/[/\\]/g, '[/\\\\]');

module.exports = mergeConfig(getDefaultConfig(__dirname), {
  watchFolders: [library],
  resolver: {
    blockList: [new RegExp(`^${own}[/\\\\].*$`)],
    nodeModulesPaths: [path.resolve(__dirname, 'node_modules')],
  },
});
