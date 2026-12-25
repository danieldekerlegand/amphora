import React, { type ReactNode } from 'react';
import { KeyboardAvoidingView, Modal, Platform, StyleSheet, View } from 'react-native';
import { SafeAreaProvider, SafeAreaView } from 'react-native-safe-area-context';
import { Label, RoundButton } from './parts';
import { space, useTheme } from './theme';

/** A page over the page: swiped away on iOS, left with the back gesture on Android, and closed on both. */
export function Sheet({ title, onClose, children }: { title?: string; onClose: () => void; children: ReactNode }) {
  const theme = useTheme();
  return (
    <Modal statusBarTranslucent animationType="slide" presentationStyle="pageSheet" onRequestClose={onClose}>
      <SafeAreaProvider>
        <SafeAreaView edges={Platform.OS === 'ios' ? ['bottom'] : ['top', 'bottom']} style={[styles.fill, { backgroundColor: theme.page }]}>
          <KeyboardAvoidingView style={styles.fill} behavior={Platform.OS === 'ios' ? 'padding' : undefined}>
            <View style={styles.bar}>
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
});
