import React, { type ReactNode } from 'react';
import { Pressable, StyleSheet, Text, View, type TextProps } from 'react-native';
import Svg, { Circle, Defs, LinearGradient, Rect, Stop } from 'react-native-svg';
import { Icon, type IconName } from './Icon';
import { maxScale, radius, space, tintOf, type, useTheme, type Tone } from './theme';

type Kind = keyof typeof type;

export function Label({ kind = 'body', color = 'text', style, ...rest }: TextProps & { kind?: Kind; color?: 'text' | Tone }) {
  const theme = useTheme();
  return <Text maxFontSizeMultiplier={maxScale} {...rest} style={[type[kind], { color: theme[color] }, style]} />;
}

export function Card({ children }: { children: ReactNode }) {
  const theme = useTheme();
  return <View style={[styles.card, { backgroundColor: theme.card, shadowColor: theme.shade }]}>{children}</View>;
}

export function Line({ inset = 0 }: { inset?: number }) {
  return <View style={{ height: StyleSheet.hairlineWidth, marginLeft: inset, backgroundColor: useTheme().line }} />;
}

/** Where a page goes on below the edge of the screen. */
export function Fade({ height }: { height: number }) {
  const { page } = useTheme();
  return (
    <View style={[styles.fade, { height }]} pointerEvents="none">
      <Svg width="100%" height="100%">
        <Defs>
          <LinearGradient id="fade" x1="0" y1="0" x2="0" y2="1">
            <Stop offset="0" stopColor={page} stopOpacity={0} /><Stop offset="0.7" stopColor={page} stopOpacity={1} />
          </LinearGradient>
        </Defs>
        <Rect width="100%" height="100%" fill="url(#fade)" />
      </Svg>
    </View>
  );
}

/** The file's kind, inside how much of it has arrived. */
export function Ring({ share, tone, icon }: { share: number | null; tone: Tone; icon: IconName }) {
  const theme = useTheme();
  const r = 22;
  const around = 2 * Math.PI * r;
  return (
    <View style={styles.ring} importantForAccessibility="no-hide-descendants" accessibilityElementsHidden>
      {share === null ? <View style={[StyleSheet.absoluteFill, styles.disc, { backgroundColor: tintOf(theme, tone) }]} /> : (
        <Svg width={48} height={48} style={StyleSheet.absoluteFill}>
          <Circle cx={24} cy={24} r={r} fill="none" stroke={tintOf(theme, tone)} strokeWidth={3.5} />
          {share > 0 && (
            <Circle cx={24} cy={24} r={r} fill="none" stroke={theme[tone]} strokeWidth={3.5} strokeLinecap="round"
              strokeDasharray={`${around * share} ${around}`} transform="rotate(-90 24 24)" />
          )}
        </Svg>
      )}
      <View><Icon name={icon} color={theme[tone]} size={22} /></View>
    </View>
  );
}

export function RoundButton({ icon, label, onPress }: { icon: IconName; label: string; onPress: () => void }) {
  const theme = useTheme();
  return (
    <Pressable accessibilityRole="button" accessibilityLabel={label} onPress={onPress}
      style={({ pressed }) => [styles.round, { backgroundColor: theme.sunken, opacity: pressed ? 0.6 : 1 }]}>
      <Icon name={icon} color={theme.text} size={20} />
    </Pressable>
  );
}

/** For a row, where the word matters more than its size. */
export function SmallButton({ label, name, onPress }: { label: string; name: string; onPress: () => void }) {
  const theme = useTheme();
  return (
    <Pressable accessibilityRole="button" accessibilityLabel={name} onPress={onPress} hitSlop={6}
      style={({ pressed }) => [styles.small, { backgroundColor: theme.sunken, opacity: pressed ? 0.6 : 1 }]}>
      <Label kind="smallStrong">{label}</Label>
    </Pressable>
  );
}

/** Android's own switch, as React Native draws it, can hardly be seen when it is off. */
export function Toggle({ value }: { value: boolean }) {
  const theme = useTheme();
  return (
    <View style={[styles.track, value ? { backgroundColor: theme.accent, borderColor: theme.accent } : { backgroundColor: theme.sunken, borderColor: theme.quiet }]}>
      <View style={value ? [styles.thumbOn, { backgroundColor: theme.onAccent }] : [styles.thumbOff, { backgroundColor: theme.quiet }]}>
        {value && <Icon name="check" color={theme.accent} size={16} />}
      </View>
    </View>
  );
}

export function Button({ label, icon, onPress, look = 'main', disabled = false }: {
  label: string; icon?: IconName; onPress: () => void; look?: 'main' | 'soft' | 'plain' | 'plain-bad'; disabled?: boolean;
}) {
  const theme = useTheme();
  const ink = { main: theme.onAccent, soft: theme.text, plain: theme.quiet, 'plain-bad': theme.bad }[look];
  const paper = { main: theme.accent, soft: theme.sunken, plain: 'transparent', 'plain-bad': 'transparent' }[look];
  return (
    <Pressable accessibilityRole="button" accessibilityState={{ disabled }} disabled={disabled} onPress={onPress}
      style={({ pressed }) => [styles.button, { backgroundColor: paper, opacity: disabled ? 0.4 : pressed ? 0.7 : 1 }]}>
      {icon && <Icon name={icon} color={ink} size={20} />}
      <Text maxFontSizeMultiplier={maxScale} style={[type.strong, { color: ink }]}>{label}</Text>
    </Pressable>
  );
}

const styles = StyleSheet.create({
  card: { borderRadius: radius.l, overflow: 'hidden' },
  fade: { position: 'absolute', left: 0, right: 0, bottom: 0 },
  ring: { width: 48, height: 48, alignItems: 'center', justifyContent: 'center' },
  disc: { borderRadius: radius.full },
  round: { width: 48, height: 48, borderRadius: radius.full, alignItems: 'center', justifyContent: 'center' },
  small: { minHeight: 48, borderRadius: radius.full, paddingHorizontal: space.l, alignItems: 'center', justifyContent: 'center' },
  track: { width: 52, height: 32, borderRadius: radius.full, borderWidth: 2, justifyContent: 'center' },
  thumbOn: { width: 24, height: 24, borderRadius: radius.full, marginLeft: 22, alignItems: 'center', justifyContent: 'center' },
  thumbOff: { width: 16, height: 16, borderRadius: radius.full, marginLeft: 6 },
  button: {
    minHeight: 52, borderRadius: radius.full, paddingHorizontal: space.xl, paddingVertical: space.m,
    flexDirection: 'row', gap: space.s, alignItems: 'center', justifyContent: 'center',
  },
});
