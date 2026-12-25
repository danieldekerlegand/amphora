import React, { useState } from 'react';
import { Platform, ScrollView, StyleSheet, Switch, TextInput, View } from 'react-native';
import { enqueue } from '@amphora/react-native';
import type { Picked } from '../pick';
import { fileIcon } from '../ui/Icon';
import { Button, Card, Label, Line, Ring } from '../ui/parts';
import { Sheet } from '../ui/Sheet';
import { space, type, useTheme } from '../ui/theme';
import { size } from '../ui/words';

export function NewUpload({ file, server, onServer, onClose }: { file: Picked; server: string; onServer: (address: string) => void; onClose: () => void }) {
  const theme = useTheme();
  const [wifiOnly, setWifiOnly] = useState(true);
  const [charging, setCharging] = useState(false);
  const [problem, setProblem] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const valid = /^https?:\/\/[^\s/]+/.test(server);
  const start = () => {
    setBusy(true);
    enqueue({
      sourceUri: file.uri, endpoint: server, contentType: file.contentType, metadata: { filename: file.name },
      networkPolicy: wifiOnly ? 'UNMETERED_ONLY' : 'ANY', requiresCharging: charging,
    }).then(onClose, () => { setBusy(false); setProblem('This file cannot be read any more. Choose it again.'); });
  };
  return (
    <Sheet title="New upload" onClose={onClose}>
      <ScrollView keyboardShouldPersistTaps="handled" contentContainerStyle={styles.content}>
        <Card>
          <View style={styles.file}>
            <Ring share={null} tone="accent" icon={fileIcon(file.contentType)} />
            <View style={styles.words}>
              <Label kind="strong" numberOfLines={2} ellipsizeMode="middle">{file.name}</Label>
              {file.size !== null && <Label kind="small" color="quiet">{size(file.size)}</Label>}
            </View>
          </View>
        </Card>
        <View style={styles.group}>
          <Card>
            <Choice title="Only on Wi-Fi" detail="Saves your mobile data" value={wifiOnly} onChange={setWifiOnly} />
            {Platform.OS !== 'ios' && <><Line inset={space.l} /><Choice title="Only while charging" detail="For very big files" value={charging} onChange={setCharging} /></>}
          </Card>
        </View>
        <View style={styles.group}>
          <Label kind="smallStrong" color="quiet" style={styles.indent}>Server</Label>
          <Card>
            <TextInput value={server} onChangeText={onServer} accessibilityLabel="Server address" placeholder="https://example.com/files/"
              placeholderTextColor={theme.quiet} selectionColor={theme.accent} autoCapitalize="none" autoCorrect={false} keyboardType="url"
              style={[type.body, styles.input, { color: theme.text }]} />
          </Card>
          <Label kind="small" color={valid ? 'quiet' : 'bad'} style={styles.indent}>
            {valid ? 'Where your files go. It has to speak the resumable upload protocol.' : 'Start with https:// and the name of the server.'}
          </Label>
        </View>
        {problem && <Label color="bad" style={styles.indent}>{problem}</Label>}
      </ScrollView>
      <View style={styles.bottom}><Button label="Upload" onPress={start} disabled={!valid || busy} /></View>
    </Sheet>
  );
}

function Choice({ title, detail, value, onChange }: { title: string; detail: string; value: boolean; onChange: (on: boolean) => void }) {
  const theme = useTheme();
  return (
    <View style={styles.choice}>
      <View style={styles.words}>
        <Label kind="strong">{title}</Label>
        <Label kind="small" color="quiet">{detail}</Label>
      </View>
      <Switch value={value} onValueChange={onChange} accessibilityLabel={title} trackColor={{ true: theme.accent, false: theme.line }} thumbColor="#FFFFFF" />
    </View>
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
