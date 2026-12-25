#!/usr/bin/env node

// Every state and reason either port can report must have a name in src/types.ts, and the other way round.

const fs = require('node:fs');
const path = require('node:path');

const read = (file) =>
  fs.readFileSync(path.resolve(__dirname, '../../..', file), 'utf8').replace(/\/\*[\s\S]*?\*\/|\/\/.*$/gm, '');
const typescript = read('packages/react-native/src/types.ts');
const kotlin = read('android/src/main/kotlin/dev/amphora/model/UploadJob.kt');
const swift = read('ios/Sources/Amphora/Model/UploadJob.swift');

const body = (source, start, end) => {
  const from = source.indexOf(start);
  if (from < 0) throw new Error(`cannot find "${start}"`);
  return source.slice(from + start.length, source.indexOf(end, from + start.length));
};
const words = (text, pattern) => [...text.matchAll(pattern)].map((match) => match[1]);

const promised = (name) => words(body(typescript, `export type ${name} =`, ';'), /'(\w+)'/g);
const inKotlin = (name) => words(body(kotlin, `enum class ${name} {`, '}').split(';')[0], /\b([A-Z][A-Z_]+)\b/g);
// As `wireName` in ios/AmphoraReactNative.swift spells them.
const inSwift = (name) =>
  words(body(swift, `public enum ${name}: String, Codable, Sendable {`, '}').split('public var')[0], /\b([a-z]\w*)\b/g)
    .filter((word) => word !== 'case')
    .map((word) => (word === 'protocolError' ? 'PROTOCOL' : word.replace(/[A-Z]/g, (letter) => `_${letter}`).toUpperCase()));

// What only one platform has.
const onlyOn = {
  android: ['FGS_QUOTA_EXHAUSTED', 'CONTENT_URI'],
  ios: ['REMAINDER_STAGING_DENIED', 'PHOTOS_ASSET', 'SECURITY_SCOPED'],
};

let wrong = 0;
for (const name of ['UploadState', 'BlockReason', 'ErrorClass', 'SourceKind']) {
  for (const [platform, actual, other] of [['android', inKotlin(name), 'ios'], ['ios', inSwift(name), 'android']]) {
    const expected = promised(name).filter((word) => !onlyOn[other].includes(word));
    const differing = [
      ...expected.filter((word) => !actual.includes(word)).map((word) => `${word} is only in types.ts`),
      ...actual.filter((word) => !expected.includes(word)).map((word) => `${word} is missing from types.ts`),
    ];
    for (const line of differing) console.error(`${name}, ${platform}: ${line}`);
    wrong += differing.length;
    if (actual.length === 0) throw new Error(`read no ${name} from ${platform}`);
  }
}
if (wrong > 0) process.exit(1);
console.log('Types: every state, block reason, error class and source kind matches both ports.');
