import React from 'react';
import { Alert, ScrollView, Share, StyleSheet, View } from 'react-native';
import type { UploadJob } from '@amphora/react-native';
import { reportOf } from '../report';
import type { Uploads } from '../useUploads';
import { Button, Card, Label, Line } from '../ui/parts';
import { Sheet } from '../ui/Sheet';
import { space, useTheme } from '../ui/theme';
import { Vessel } from '../ui/Vessel';
import { clock, fraction, isRenewed, nameOf, percent, size, tell, timeLeft } from '../ui/words';

const main = {
  pause: { label: 'Pause', icon: 'pause', look: 'soft' },
  resume: { label: 'Resume', icon: 'play', look: 'main' },
  retry: { label: 'Try again', icon: 'retry', look: 'main' },
} as const;

export function Details({ job, uploads, onRenew, onClose }: {
  job: UploadJob; uploads: Uploads; onRenew: (job: UploadJob) => void; onClose: () => void;
}) {
  const theme = useTheme();
  const { now, run } = uploads;
  const told = tell(job, now);
  const speed = uploads.speeds[job.id];
  const history = uploads.heard.filter(({ event }) => event.type === 'stateChanged' && event.job.id === job.id);
  const facts: [string, string][] = [
    ['Sent', `${size(job.bytesTransferred)} of ${size(job.sizeBytes)}`],
    ...(job.state === 'UPLOADING' && speed ? [['Speed', `${size(speed)}/s`]] as [string, string][] : []),
    ['Added', clock(job.createdAt)],
    ...(job.completedAt ? [['Finished', clock(job.completedAt)]] as [string, string][] : []),
  ];
  const left = job.state === 'UPLOADING' && speed ? ` · ${timeLeft((job.sizeBytes - job.bytesTransferred) / speed)} left` : '';
  const askToCancel = () => Alert.alert(`Cancel “${nameOf(job)}”?`, 'What was sent so far is deleted from the server. The file on your phone stays.', [
    { text: 'Keep uploading', style: 'cancel' },
    { text: 'Cancel upload', style: 'destructive', onPress: () => { run('cancel', job.id); onClose(); } },
  ]);
  return (
    <Sheet onClose={onClose}>
      <ScrollView contentContainerStyle={styles.content}>
        <View style={styles.hero}>
          <Vessel share={fraction(job)} tone={told.tone} theme={theme} height={176} />
          {(told.group !== 'attention' || job.bytesTransferred > 0) && <Label kind="title">{`${percent(job)}%`}</Label>}
          <Label kind="heading" style={styles.centered}>{nameOf(job)}</Label>
          <Label color={told.tone === 'accent' ? 'quiet' : told.tone} kind="strong" style={styles.centered}>{told.short}{left}</Label>
          <Label color="quiet" style={styles.centered}>{told.long}</Label>
        </View>
        {(told.main || told.renew || told.canCancel) && (
          <View style={styles.actions}>
            {told.renew && !isRenewed(job, uploads.jobs ?? [])
              && <Button label={told.renew === 'choose' ? 'Choose it again' : 'Upload again'} icon={told.renew === 'choose' ? 'file' : 'retry'} onPress={() => { onClose(); onRenew(job); }} />}
            {told.main && <Button {...main[told.main]} onPress={() => run(told.main!, job.id)} />}
            {told.canCancel && <Button label="Cancel upload" look="plain-bad" onPress={askToCancel} />}
          </View>
        )}
        <Card>
          {facts.map(([name, value], index) => (
            <View key={name}>
              {index > 0 && <Line inset={space.l} />}
              <View style={styles.fact} accessible accessibilityLabel={`${name}, ${value}`}>
                <Label color="quiet">{name}</Label>
                <Label style={styles.value}>{value}</Label>
              </View>
            </View>
          ))}
        </Card>
        {history.length > 0 && (
          <View style={styles.history}>
            <Label kind="smallStrong" color="quiet" accessibilityRole="header" style={styles.indent}>Activity since you opened the app</Label>
            <Card>
              {history.map(({ at, event }, index) => 'job' in event && (
                <View key={`${at} ${index}`}>
                  {index > 0 && <Line inset={space.l} />}
                  <View style={styles.fact}>
                    <Label>{event.job.state === 'RETRY_WAIT' ? 'Lost the connection' : tell(event.job, at).short}</Label>
                    <Label color="quiet">{clock(at)}</Label>
                  </View>
                </View>
              ))}
            </Card>
          </View>
        )}
        <Button label="Share a test report" icon="share" look="soft" onPress={() => { Share.share({ message: reportOf(job, uploads) }).catch(() => undefined); }} />
      </ScrollView>
    </Sheet>
  );
}

const styles = StyleSheet.create({
  content: { padding: space.l, paddingBottom: space.xxl, gap: space.xl },
  hero: { alignItems: 'center', gap: space.s, paddingHorizontal: space.l },
  centered: { textAlign: 'center' },
  actions: { gap: space.s },
  fact: { flexDirection: 'row', justifyContent: 'space-between', gap: space.l, paddingHorizontal: space.l, paddingVertical: space.m + 2 },
  value: { flexShrink: 1, textAlign: 'right' },
  history: { gap: space.s },
  indent: { marginLeft: space.l },
});
