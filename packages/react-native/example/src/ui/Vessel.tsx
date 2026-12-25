import React from 'react';
import Svg, { ClipPath, Defs, G, Path, Rect } from 'react-native-svg';
import { tintOf, type Theme, type Tone } from './theme';

const body = 'M45 12H75Q79 12 79 16Q79 21 73 22C71 38 72 50 79 57C99 67 107 83 105 104C102 138 81 163 69 180Q60 190 51 180C39 163 18 138 15 104C13 83 21 67 41 57C48 50 49 38 47 22Q41 21 41 16Q41 12 45 12Z';
const handles = 'M48 29C28 24 17 42 26 66M72 29C92 24 103 42 94 66';
const top = 52;
const bottom = 185;
const stopper = 'M48 11V6Q48 3 51 3H69Q72 3 72 6V11Z';
const crack = 'M69 58L58 80L71 98L55 121L64 140';

/** The library's own jar, as full as the upload is, closed once all of it has arrived, and cracked if it failed. */
export function Vessel({ share, tone, theme, height }: { share: number; tone: Tone; theme: Theme; height: number }) {
  const color = theme[tone];
  const level = share >= 1 ? 12 : bottom - share * (bottom - top);
  return (
    <Svg width={height * 0.6} height={height} viewBox="0 0 120 200">
      <Defs><ClipPath id="body"><Path d={body} /></ClipPath></Defs>
      <Path d={handles} stroke={color} strokeWidth={5} strokeLinecap="round" fill="none" />
      <Path d={body} fill={tintOf(theme, tone)} />
      {share > 0 && (
        <G clipPath="url(#body)">
          <Rect x={0} y={level} width={120} height={200 - level} fill={color} />
          {share < 1 && <Path d={`M0 ${level + 0.5}V${level - 3}Q30 ${level - 9} 60 ${level - 3}T120 ${level - 3}V${level + 0.5}Z`} fill={color} />}
        </G>
      )}
      {tone === 'bad' && <Path d={crack} stroke={color} strokeWidth={3.5} strokeLinecap="round" strokeLinejoin="round" fill="none" />}
      <Path d={body} stroke={color} strokeWidth={3.5} strokeLinejoin="round" fill="none" />
      {share >= 1 && (
        <>
          <Path d={stopper} fill={color} />
          <Path d="M46 14.5H74M44 106L55 117L77 93" stroke={theme.card} strokeWidth={4} strokeLinecap="round" strokeLinejoin="round" fill="none" />
        </>
      )}
    </Svg>
  );
}
