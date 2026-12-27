import React, { type ReactNode } from 'react';
import { KeyboardAvoidingView, Modal, Platform, StyleSheet, View } from 'react-native';
import { initialWindowMetrics, SafeAreaProvider, SafeAreaView } from 'react-native-safe-area-context';
import { Label, RoundButton } from './parts';
import { space, useTheme } from './theme';

/** iOS forgets a sheet that is asked for while another is still on its way out, so what comes next waits for `onGone`. */
export interface Leaving { visible: boolean; onGone: () => void }

/** A page over the page: swiped away on iOS, left with the back gesture on Android, and closed on both. What is in it leaves room at the bottom. */
export function Sheet({ title, visible, onGone, onClose, children }: {
  title?: string; onClose: () => void; children: ReactNode;
} & Leaving) {
  const theme = useTheme();
  return (
    <Modal statusBarTranslucent animationType="slide" presentationStyle="pageSheet" onRequestClose={onClose}
      visible={visible} onDismiss={onGone} onShow={() => console.log(`AMPHORA-SHEET ${title ?? 'Details'}`) /* e2e waits for it */}>
      <SafeAreaProvider initialMetrics={initialWindowMetrics}>
        <SafeAreaView edges={Platform.OS === 'ios' ? [] : ['top']} style={[styles.fill, { backgroundColor: theme.page }]}>
          <KeyboardAvoidingView style={styles.fill} behavior={Platform.OS === 'ios' ? 'padding' : undefined}>
            {/* On the side where each system has it. */}
            <View style={[styles.bar, Platform.OS === 'android' && styles.android]}>
              <Label kind="heading" accessibilityRole="header">{title ?? ''}</Label>
              <RoundButton icon="close" label="Close" onPress={onClose} />
            </View>
            {children}
          </KeyboardAvoidingView>
        </SafeAreaView>
      </SafeAreaProvider>
    </Modal>
  );
}

const styles = StyleSheet.create({
  fill: { flex: 1 },
  bar: { flexDirection: 'row', justifyContent: 'space-between', alignItems: 'center', padding: space.l, paddingBottom: space.xs },
  android: { flexDirection: 'row-reverse', justifyContent: 'flex-end', gap: space.m },
});
