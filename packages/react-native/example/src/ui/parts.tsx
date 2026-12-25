import React, { type ReactNode } from 'react';
import { Pressable, StyleSheet, Text, View, type TextProps } from 'react-native';
import Svg, { Circle } from 'react-native-svg';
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
    <Pressable accessibilityRole="button" accessibilityLabel={label} onPress={onPress} hitSlop={4}
      style={({ pressed }) => [styles.round, { backgroundColor: theme.sunken, opacity: pressed ? 0.6 : 1 }]}>
      <Icon name={icon} color={theme.text} size={20} />
    </Pressable>
  );
}

export function Button({ label, icon, onPress, look = 'main', disabled = false }: {
  label: string; icon?: IconName; onPress: () => void; look?: 'main' | 'soft' | 'plain-bad'; disabled?: boolean;
}) {
  const theme = useTheme();
  const ink = { main: theme.onAccent, soft: theme.text, 'plain-bad': theme.bad }[look];
  const paper = { main: theme.accent, soft: theme.sunken, 'plain-bad': 'transparent' }[look];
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
  ring: { width: 48, height: 48, alignItems: 'center', justifyContent: 'center' },
  disc: { borderRadius: radius.full },
  round: { width: 40, height: 40, borderRadius: radius.full, alignItems: 'center', justifyContent: 'center' },
  button: {
    minHeight: 52, borderRadius: radius.full, paddingHorizontal: space.xl, paddingVertical: space.m,
    flexDirection: 'row', gap: space.s, alignItems: 'center', justifyContent: 'center',
  },
});
