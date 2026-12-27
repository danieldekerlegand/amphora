import React, { useContext } from 'react';
import { Alert, Linking, Platform, ScrollView, Share, StyleSheet, View } from 'react-native';
import { useSafeAreaInsets } from 'react-native-safe-area-context';
import type { UploadJob } from '@amphora/react-native';
import { DeviceContext } from '../device';
import { reportOf } from '../report';
import type { Uploads } from '../useUploads';
import { Button, Card, Fade, Label, Line } from '../ui/parts';
import { Sheet, type Leaving } from '../ui/Sheet';
import { space, useTheme } from '../ui/theme';
import { Vessel } from '../ui/Vessel';
import { clock, fraction, isRenewed, nameOf, percent, serverName, size, tell, timeLeft } from '../ui/words';

const main = {
  pause: { label: 'Pause', icon: 'pause', look: 'soft' },
  resume: { label: 'Resume', icon: 'play', look: 'main' },
  retry: { label: 'Try again', icon: 'retry', look: 'main' },
} as const;

export function Details({ job, uploads, onRenew, onAdd, onClose, ...leaving }: {
  job: UploadJob; uploads: Uploads; onRenew: (job: UploadJob) => void; onAdd: () => void;
  /** `next` once this page is gone. */
  onClose: (next?: () => void) => void;
} & Leaving) {
  const theme = useTheme();
  const { bottom } = useSafeAreaInsets();
  const { now, run } = uploads;
  const told = tell(job, now, uploads.conditions);
  const done = job.state === 'COMPLETED';
  const speed = uploads.speeds[job.id];
  const device = useContext(DeviceContext);
  const history = uploads.heard.filter(({ event }) => event.type === 'stateChanged' && event.job.id === job.id);
  const facts: [string, string][] = [
    ...(done ? [] : job.bytesTransferred === 0 ? [['Size', size(job.sizeBytes)]] as [string, string][] : [['Sent', `${size(job.bytesTransferred)} of ${size(job.sizeBytes)}`]] as [string, string][]),
    ...(job.state === 'UPLOADING' && speed ? [['Speed', `${size(speed)}/s`]] as [string, string][] : []),
    [done ? 'Sent to' : 'Sending to', serverName(job.endpoint)],
    ['Added', clock(job.createdAt)],
    ...(job.completedAt ? [['Finished', clock(job.completedAt)]] as [string, string][] : []),
  ];
  const left = job.state === 'UPLOADING' && speed ? ` · ${timeLeft((job.sizeBytes - job.bytesTransferred) / speed)} left` : '';
  const lost = history.filter(({ event }) => 'job' in event && event.job.state === 'RETRY_WAIT').length;
  const proud = lost > 0 ? ` It lost the connection ${lost === 1 ? 'once' : `${lost} times`}, and carried on each time.` : '';
  const askToCancel = () => Alert.alert(`Cancel “${nameOf(job)}”?`, 'What was sent so far is deleted from the server. The file on your phone stays.', [
    { text: 'Keep uploading', style: 'cancel' },
    { text: 'Cancel upload', style: 'destructive', onPress: () => onClose(() => run('cancel', job.id)) },
  ]);
  return (
    <Sheet onClose={() => onClose()} {...leaving}>
      <ScrollView contentContainerStyle={[styles.content, { paddingBottom: space.xxl + bottom }]}>
        <View style={styles.hero}>
          <Vessel share={fraction(job)} tone={told.tone} theme={theme} height={148} closing />
          {done ? <Label kind="title">Uploaded</Label> : (told.group !== 'attention' || job.bytesTransferred > 0) && <Label kind="title">{`${percent(job)}%`}</Label>}
          <Label kind="heading" style={styles.centered}>{nameOf(job)}</Label>
          {!done && <Label color={told.tone === 'accent' ? 'quiet' : told.tone} kind="strong" style={styles.centered}>{told.short}{left}</Label>}
          <Label color="quiet" style={styles.centered}>{told.long}{done && proud ? `.${proud}` : ''}</Label>
        </View>
        {(told.main || told.renew || told.canCancel || told.canRemove) && (
          <View style={styles.actions}>
            {told.renew && !isRenewed(job, uploads.jobs ?? [])
              && <Button label={told.renew === 'choose' ? 'Choose it again' : 'Upload again'} icon={told.renew === 'choose' ? 'file' : 'retry'} onPress={() => onClose(() => onRenew(job))} />}
            {told.way === 'mobile' && <Button label={`Use mobile data (${size(job.sizeBytes - job.bytesTransferred)})`} icon="cell" look="soft" onPress={() => run('allowMobileData', job.id)} />}
            {told.way === 'space' && Platform.OS === 'android'
              && <Button label="Free up space" icon="disk" onPress={() => { Linking.sendIntent('android.settings.INTERNAL_STORAGE_SETTINGS').catch(() => undefined); }} />}
            {done && <Button label="Upload another" icon="add" look="soft" onPress={() => onClose(onAdd)} />}
            {told.main && <Button {...main[told.main]} {...(told.way && { look: 'plain' })} onPress={() => run(told.main!, job.id)} />}
            {told.canCancel && <Button label="Cancel upload" look="plain-bad" onPress={askToCancel} />}
            {told.canRemove && <Button label="Remove from list" look="plain" onPress={() => onClose(() => run('remove', job.id))} />}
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
            <Label kind="smallStrong" color="quiet" accessibilityRole="header" style={styles.indent}>Activity</Label>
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
        <Button label="Share details" icon="share" look="plain" onPress={() => { Share.share({ message: reportOf(job, uploads, device) }).catch(() => undefined); }} />
      </ScrollView>
      <Fade height={bottom + space.xxl} />
    </Sheet>
  );
}

const styles = StyleSheet.create({
  content: { padding: space.l, paddingBottom: space.xxl, gap: space.l },
  hero: { alignItems: 'center', gap: space.s, paddingHorizontal: space.l },
  centered: { textAlign: 'center' },
  actions: { gap: space.s },
  fact: { flexDirection: 'row', justifyContent: 'space-between', gap: space.l, paddingHorizontal: space.l, paddingVertical: space.m + 2 },
  value: { flexShrink: 1, textAlign: 'right' },
  history: { gap: space.s },
  indent: { marginLeft: space.l },
});
