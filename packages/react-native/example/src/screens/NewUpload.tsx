import React, { useState } from 'react';
import { Platform, Pressable, ScrollView, StyleSheet, Switch, TextInput, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import { enqueue, type Conditions } from '@amphora/react-native';
import type { Picked } from '../pick';
import { fileIcon } from '../ui/Icon';
import { Button, Card, Label, Line, Ring, SmallButton, Toggle } from '../ui/parts';
import { Sheet, type Leaving } from '../ui/Sheet';
import { space, type, useTheme } from '../ui/theme';
import { serverName, shortName, size } from '../ui/words';

export function NewUpload({ file, server, network, onServer, onClose, ...leaving }: {
  file: Picked; server: string; network?: Conditions['network']; onServer: (address: string) => void; onClose: (left: boolean) => void;
} & Leaving) {
  const theme = useTheme();
  const { bottom } = useSafeAreaInsets();
  const [wifiOnly, setWifiOnly] = useState(true);
  const [charging, setCharging] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [editing, setEditing] = useState(false);
  const metered = network === 'METERED' || network === 'LOW_DATA';
  const waits = network === 'UNAVAILABLE' ? 'You are offline. It starts by itself when you are back.'
    : wifiOnly && metered ? 'You are on mobile data now. It starts by itself on Wi-Fi.' : null;
  const valid = /^https?:\/\/[^\s/]+/.test(server);
  const start = () => {
    setBusy(true);
    // The sheet stays until this is answered. Closed before, it would give the file back that the upload is to read.
    enqueue({
      sourceUri: file.uri, endpoint: server, contentType: file.contentType, metadata: { filename: file.name },
      networkPolicy: wifiOnly ? 'UNMETERED_ONLY' : 'ANY', requiresCharging: charging,
    }).then(() => onClose(false), (error) => {
      console.warn(error);
      setBusy(false);
      setProblem(error.code === 'E_REQUEST' ? 'This upload cannot be sent like this. Check the server’s address.'
        : 'This file could not be added. Choose it again, and check that your phone is not full.');
    });
  };
  return (
    <Sheet title="New upload" onClose={() => { if (!busy) onClose(true); }} {...leaving}>
      <ScrollView keyboardShouldPersistTaps="handled" contentContainerStyle={styles.content}>
        <Card>
          <View style={styles.file}>
            <Ring share={null} tone="accent" icon={fileIcon(file.contentType)} />
            <View style={styles.words}>
              <Label kind="strong">{shortName(file.name, 80)}</Label>
              {file.size !== null && <Label kind="small" color="quiet">{size(file.size)}</Label>}
            </View>
          </View>
        </Card>
        <View style={styles.group}>
          <Card>
            <Choice title="Only on Wi-Fi" detail={wifiOnly && waits ? waits : metered && file.size ? `Uses ${size(file.size)} of your mobile data` : 'Saves your mobile data'} warns={(wifiOnly && waits !== null) || metered} value={wifiOnly} onChange={setWifiOnly} />
            {Platform.OS !== 'ios' && <><Line inset={space.l} /><Choice title="Only while charging" detail="Saves your battery" value={charging} onChange={setCharging} /></>}
          </Card>
          {waits && !wifiOnly && <Label kind="small" color="wait" style={styles.indent}>{waits}</Label>}
        </View>
        <View style={styles.group}>
          <Label kind="smallStrong" color="quiet" style={styles.indent}>Sending to</Label>
          <Card>
            {!editing && valid ? (
              <View style={styles.choice}>
                <View style={styles.words}>
                  <Label kind="strong" numberOfLines={1}>{serverName(server)}</Label>
                </View>
                <SmallButton label="Change" name="Change the server" onPress={() => setEditing(true)} />
              </View>
            ) : <TextInput autoFocus={editing} onEndEditing={() => setEditing(false)} value={server} onChangeText={onServer} accessibilityLabel="Server address" placeholder="https://example.com/files/"
              placeholderTextColor={theme.quiet} selectionColor={theme.accent} autoCapitalize="none" autoCorrect={false} keyboardType="url"
              style={[type.body, styles.input, { color: theme.text }]} />}
          </Card>
          {(editing || !valid) && (
            <Label kind="small" color={valid ? 'quiet' : 'bad'} style={styles.indent}>
              {valid ? 'The address of a tus server.' : 'Start with https:// and the name of the server.'}
            </Label>
          )}
        </View>
        {problem && <Label color="bad" style={styles.indent}>{problem}</Label>}
      </ScrollView>
      <View style={[styles.bottom, { paddingBottom: space.l + bottom }]}><Button label={waits && network !== 'UNAVAILABLE' ? 'Upload on Wi-Fi' : 'Upload'} onPress={start} disabled={!valid || busy} /></View>
    </Sheet>
  );
}

function Choice({ title, detail, warns = false, value, onChange }: { title: string; detail: string; warns?: boolean; value: boolean; onChange: (on: boolean) => void }) {
  const theme = useTheme();
  const words = (
    <View style={styles.words}>
      <Label kind="strong">{title}</Label>
      <Label kind="small" color={warns ? 'wait' : 'quiet'}>{detail}</Label>
    </View>
  );
  if (Platform.OS === 'ios') return (
    <View style={styles.choice}>
      {words}
      <Switch value={value} onValueChange={onChange} accessibilityLabel={title} trackColor={{ true: theme.accent }} thumbColor={value ? theme.onAccent : undefined} />
    </View>
  );
  return (
    <Pressable style={styles.choice} onPress={() => onChange(!value)} accessibilityRole="switch" accessibilityState={{ checked: value }}
      accessibilityLabel={`${title}, ${detail}`}>
      {words}
      <Toggle value={value} />
    </Pressable>
  );
}

const styles = StyleSheet.create({
  content: { padding: space.l, gap: space.xl },
  file: { flexDirection: 'row', alignItems: 'center', gap: space.m, padding: space.l },
  words: { flex: 1, gap: 2 },
  group: { gap: space.s },
  indent: { marginHorizontal: space.l },
  choice: { flexDirection: 'row', alignItems: 'center', gap: space.l, paddingHorizontal: space.l, paddingVertical: space.m },
  input: { paddingHorizontal: space.l, paddingVertical: space.l },
  bottom: { padding: space.l },
});
