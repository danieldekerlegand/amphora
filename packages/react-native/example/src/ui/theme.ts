import { Platform, StyleSheet, useColorScheme } from 'react-native';

const light = {
  page: '#F6F2EE', card: '#FFFFFF', sunken: '#EFE8E1', line: '#E4DBD2',
  text: '#221C18', quiet: '#6B5F56',
  accent: '#B0452A', onAccent: '#FFFFFF', tint: '#F7E4DC',
  good: '#2E6F4E', goodTint: '#E0EFE6', wait: '#835A12', waitTint: '#F6EAD0', bad: '#A8123E', badTint: '#FBE2E8',
  shade: 'rgba(34, 28, 24, 0.06)',
  /** Behind the white thumb of the iPhone's switch. */
  track: '#B0452A',
};
const dark: typeof light = {
  page: '#13100E', card: '#2A231F', sunken: '#3A312B', line: '#463B34',
  text: '#F5EFEA', quiet: '#B0A298',
  accent: '#F0906F', onAccent: '#2A0F07', tint: '#43261C',
  good: '#7CC9A0', goodTint: '#1D3529', wait: '#E3B75E', waitTint: '#3A2D12', bad: '#FF9DB2', badTint: '#47202B',
  shade: 'transparent', track: '#C2553A',
};
export type Theme = typeof light;
export type Tone = 'accent' | 'good' | 'wait' | 'bad' | 'quiet';

export const useTheme = (): Theme => (useColorScheme() === 'dark' ? dark : light);
export const tintOf = (theme: Theme, tone: Tone) =>
  ({ accent: theme.tint, good: theme.goodTint, wait: theme.waitTint, bad: theme.badTint, quiet: theme.sunken })[tone];

export const space = { xs: 4, s: 8, m: 12, l: 16, xl: 24, xxl: 32 };
export const radius = { s: 10, m: 14, l: 22, full: 999 };

const figures = { fontVariant: ['tabular-nums' as const] };
/** Sizes grow with the system's text size, up to `maxScale` where a line has nowhere to go. */
export const type = StyleSheet.create({
  title: { fontSize: 34, lineHeight: 41, fontWeight: '700', letterSpacing: Platform.OS === 'ios' ? 0.3 : -0.4 },
  number: { fontSize: 28, lineHeight: 34, fontWeight: '700', letterSpacing: -0.4, ...figures },
  heading: { fontSize: 20, lineHeight: 26, fontWeight: '700' },
  strong: { fontSize: 16, lineHeight: 22, fontWeight: '600' },
  body: { fontSize: 16, lineHeight: 23, ...figures },
  small: { fontSize: 14, lineHeight: 19, ...figures },
  smallStrong: { fontSize: 14, lineHeight: 19, fontWeight: '600', ...figures },
});
export const maxScale = 1.6;
